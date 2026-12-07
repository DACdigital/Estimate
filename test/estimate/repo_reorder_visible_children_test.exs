defmodule Estimate.RepoReorderVisibleChildrenTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.{Epic, Task}
  alias Estimate.Repo

  describe "merge_visible_order/2" do
    test "visible ids fill their own slots in the new order; hidden ids stay put" do
      assert {:ok, [:c, :h, :a, :b]} = Repo.merge_visible_order([:a, :h, :b, :c], [:c, :a, :b])
      assert {:ok, [:h1, :b, :h2, :a]} = Repo.merge_visible_order([:h1, :a, :h2, :b], [:b, :a])
    end

    test "a full list is a plain reorder" do
      assert {:ok, [:c, :a, :b]} = Repo.merge_visible_order([:a, :b, :c], [:c, :a, :b])
    end

    test "an empty list keeps the current order" do
      assert {:ok, [:a, :b]} = Repo.merge_visible_order([:a, :b], [])
    end

    test "an unknown id or a duplicate is rejected" do
      assert :error = Repo.merge_visible_order([:a, :b], [:b, :x])
      assert :error = Repo.merge_visible_order([:a, :b], [:b, :b])
      assert :error = Repo.merge_visible_order([:a, :b], [:a, :b, :a])
    end
  end

  describe "reorder_visible_children/4" do
    setup do
      %{user: owner} = user_with_organization_fixture()
      est = estimation_fixture(project_fixture(nil, owner))

      [a, h, b, c] =
        for {n, p} <- [{"A", 0}, {"H", 1}, {"B", 2}, {"C", 3}],
            do: epic_fixture(est, %{name: n, position: p})

      %{est: est, a: a.id, h: h.id, b: b.id, c: c.id}
    end

    defp order(est_id) do
      Repo.all(
        from(e in Epic,
          where: e.estimation_id == ^est_id,
          order_by: [e.position, e.inserted_at, e.id],
          select: {e.id, e.position}
        )
      )
    end

    test "merges the visible order around a hidden child and writes positions 0..n-1", ctx do
      assert {:ok, merged} =
               Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, [
                 ctx.c,
                 ctx.a,
                 ctx.b
               ])

      assert merged == [ctx.c, ctx.h, ctx.a, ctx.b]
      assert order(ctx.est.id) == Enum.with_index(merged)
    end

    test "a full list reorders every child", ctx do
      ids = [ctx.b, ctx.c, ctx.h, ctx.a]
      assert {:ok, ^ids} = Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, ids)
      assert Enum.map(order(ctx.est.id), &elem(&1, 0)) == ids
    end

    test "an id that is not a child (deleted, or another parent's) is stale and writes nothing",
         ctx do
      other = epic_fixture(estimation_fixture(), %{name: "X"})
      before = order(ctx.est.id)

      assert {:error, :stale_reorder} =
               Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, [ctx.b, other.id])

      assert {:error, :stale_reorder} =
               Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, [ctx.b, ctx.b])

      assert order(ctx.est.id) == before
      assert Repo.get!(Epic, other.id).position == 0
    end

    test "a child added elsewhere that the client has not seen keeps its slot", ctx do
      new = epic_fixture(ctx.est, %{name: "New"})

      assert {:ok, merged} =
               Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, [
                 ctx.c,
                 ctx.h,
                 ctx.b,
                 ctx.a
               ])

      assert merged == [ctx.c, ctx.h, ctx.b, ctx.a, new.id]
    end

    test "ties left by concurrent creates are normalized", ctx do
      Repo.update_all(from(e in Epic, where: e.estimation_id == ^ctx.est.id), set: [position: 0])
      assert {:ok, merged} = Repo.reorder_visible_children(Epic, :estimation_id, ctx.est.id, [])
      assert Enum.map(order(ctx.est.id), &elem(&1, 1)) == [0, 1, 2, 3]
      assert Enum.map(order(ctx.est.id), &elem(&1, 0)) == merged
    end
  end

  describe "EstimationEngine reorders with hidden children" do
    setup do
      %{user: owner} = user_with_organization_fixture()
      est = estimation_fixture(project_fixture(nil, owner))
      epic = epic_fixture(est, %{name: "E", position: 0})
      hidden_epic = epic_fixture(est, %{name: "Hidden", position: 1})
      last_epic = epic_fixture(est, %{name: "Last", position: 2})

      [t1, hidden, t2] =
        for {n, p, prio} <- [{"T1", 0, "must"}, {"Hid", 1, "wont"}, {"T2", 2, "must"}],
            do: task_fixture(epic, %{name: n, position: p, priority: prio})

      %{
        est: est,
        epic: epic,
        hidden_epic: hidden_epic,
        last_epic: last_epic,
        t1: t1,
        hidden: hidden,
        t2: t2
      }
    end

    # broadcast_from/4 skips the sender, so reorder from another process.
    defp from_other_process(fun), do: fun |> Elixir.Task.async() |> Elixir.Task.await()

    test "reorder_tasks with only the visible tasks saves and broadcasts the merged order", ctx do
      EstimationEngine.subscribe(ctx.est.id)

      expected = [ctx.t2.id, ctx.hidden.id, ctx.t1.id]

      assert {:ok, ^expected} =
               from_other_process(fn ->
                 EstimationEngine.reorder_tasks(ctx.epic.id, [ctx.t2.id, ctx.t1.id])
               end)

      assert_receive {:tasks_reordered, epic_id, ^expected}
      assert epic_id == ctx.epic.id

      assert Repo.all(
               from(t in Task,
                 where: t.epic_id == ^ctx.epic.id,
                 order_by: t.position,
                 select: t.id
               )
             ) == expected
    end

    test "reorder_epics with a fully hidden epic saves and broadcasts the merged order", ctx do
      EstimationEngine.subscribe(ctx.est.id)

      expected = [ctx.last_epic.id, ctx.hidden_epic.id, ctx.epic.id]

      assert {:ok, ^expected} =
               from_other_process(fn ->
                 EstimationEngine.reorder_epics(ctx.est.id, [ctx.last_epic.id, ctx.epic.id])
               end)

      assert_receive {:epics_reordered, ^expected}
    end

    test "a stale list is rejected without a broadcast", ctx do
      EstimationEngine.subscribe(ctx.est.id)
      {:ok, _} = EstimationEngine.delete_task(ctx.t1)

      assert {:error, :stale_reorder} =
               from_other_process(fn ->
                 EstimationEngine.reorder_tasks(ctx.epic.id, [ctx.t2.id, ctx.t1.id])
               end)

      refute_receive {:tasks_reordered, _, _}
    end
  end
end
