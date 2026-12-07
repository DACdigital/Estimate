defmodule EstimateWeb.EstimatorLive.StructureTest do
  use ExUnit.Case, async: true

  alias EstimateWeb.EstimatorLive.Structure

  @t0 ~U[2026-12-01 10:00:00Z]
  @t1 ~U[2026-12-01 11:00:00Z]

  defp task(id, position, inserted_at \\ @t0, epic_id \\ "e1"),
    do: %{id: id, epic_id: epic_id, position: position, inserted_at: inserted_at, estimates: []}

  defp epic(id, position, tasks, inserted_at \\ @t0),
    do: %{id: id, position: position, inserted_at: inserted_at, tasks: tasks}

  defp est(epics), do: %{epics: epics}

  defp task_ids({:ok, est}, epic_id),
    do: est.epics |> Enum.find(&(&1.id == epic_id)) |> Map.fetch!(:tasks) |> Enum.map(& &1.id)

  test "put_task keeps read order: position, then inserted_at, then id; nil position last" do
    e = est([epic("e1", 0, [task("a", 0), task("c", 1), task("z", nil)])])

    assert task_ids(Structure.put_task(e, task("b", 1)), "e1") == ["a", "b", "c", "z"]
    assert task_ids(Structure.put_task(e, task("d", 1)), "e1") == ["a", "c", "d", "z"]
    assert task_ids(Structure.put_task(e, task("0", 1, @t1)), "e1") == ["a", "c", "0", "z"]
    assert task_ids(Structure.put_task(e, task("y", nil)), "e1") == ["a", "c", "y", "z"]
  end

  test "put_task replaces a task already there and loads no estimates for a new one" do
    e = est([epic("e1", 0, [task("a", 0), task("b", 1)])])
    new = %{task("b", 3) | estimates: %Ecto.Association.NotLoaded{}}

    assert {:ok, %{epics: [%{tasks: [_, b]}]}} = Structure.put_task(e, new)
    assert b.position == 3 and b.estimates == []
    assert Structure.put_task(e, task("x", 0, @t0, "unknown")) == :error
  end

  test "drop_task and drop_epic, :error for unknown ids" do
    e = est([epic("e1", 0, [task("a", 0), task("b", 1)]), epic("e2", 1, [])])

    assert task_ids(Structure.drop_task(e, "a"), "e1") == ["b"]
    assert Structure.drop_task(e, "nope") == :error
    assert {:ok, %{epics: [%{id: "e2"}]}} = Structure.drop_epic(e, "e1")
    assert Structure.drop_epic(e, "nope") == :error
  end

  test "put_epic adds an epic without tasks in read order; one already there is an error" do
    e = est([epic("e1", 0, []), epic("e3", 2, [])])
    new = %{epic("e2", 1, []) | tasks: %Ecto.Association.NotLoaded{}}

    assert {:ok, %{epics: epics}} = Structure.put_epic(e, new)
    assert Enum.map(epics, & &1.id) == ["e1", "e2", "e3"]
    assert Enum.at(epics, 1).tasks == []
    assert Structure.put_epic(e, epic("e1", 5, [])) == :error
  end

  test "reorders set positions 0..n-1 and refuse ids that differ from the children" do
    e = est([epic("e1", 0, [task("a", 0), task("b", 1), task("c", 2)]), epic("e2", 1, [])])

    assert {:ok, %{epics: [e1, _]}} = Structure.reorder_tasks(e, "e1", ["c", "a", "b"])
    assert Enum.map(e1.tasks, &{&1.id, &1.position}) == [{"c", 0}, {"a", 1}, {"b", 2}]
    assert Structure.reorder_tasks(e, "e1", ["c", "a"]) == :error
    assert Structure.reorder_tasks(e, "e1", ["c", "a", "x"]) == :error
    assert Structure.reorder_tasks(e, "nope", []) == :error

    assert {:ok, %{epics: [%{id: "e2", position: 0}, %{id: "e1", position: 1}]}} =
             Structure.reorder_epics(e, ["e2", "e1"])

    assert Structure.reorder_epics(e, ["e2"]) == :error
  end
end
