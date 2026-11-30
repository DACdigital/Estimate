defmodule Estimate.EstimationEngine.PositionOnCreateTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}
  alias Estimate.EstimationEngine

  setup do
    %{user: user} = user_with_organization_fixture()
    est = estimation_fixture(project_fixture(nil, user))

    # estimation_fixture may seed roles; the role tests need a clean estimation
    Estimate.Repo.delete_all(
      Ecto.Query.from(r in Estimate.EstimationEngine.EstimationRole,
        where: r.estimation_id == ^est.id
      )
    )

    %{est: est, user: user}
  end

  defp epic(est, extra) do
    EstimationEngine.create_epic(Map.merge(%{"estimation_id" => est.id, "name" => "E"}, extra))
  end

  defp task(epic, extra) do
    EstimationEngine.create_task(Map.merge(%{"epic_id" => epic.id, "name" => "T"}, extra))
  end

  defp task_with_estimates(epic, extra) do
    EstimationEngine.create_task_with_estimates(
      epic.id,
      Map.merge(%{"name" => "T"}, extra),
      %{}
    )
  end

  defp role(est, extra) do
    EstimationEngine.create_role(
      Map.merge(%{"estimation_id" => est.id, "name" => "R", "abbreviation" => "R"}, extra)
    )
  end

  describe "create_epic/1" do
    test "appends after the highest sibling", %{est: est} do
      {:ok, _} = epic(est, %{"position" => 0})
      {:ok, _} = epic(est, %{"position" => 5})
      assert {:ok, %{position: 6}} = epic(est, %{})
    end

    test "first epic is 0, and nil counts as absent", %{est: est} do
      assert {:ok, %{position: 0}} = epic(est, %{})
      assert {:ok, %{position: 1}} = epic(est, %{"position" => nil})
    end

    test "explicit 0 is honoured", %{est: est} do
      {:ok, _} = epic(est, %{"position" => 3})
      assert {:ok, %{position: 0}} = epic(est, %{"position" => 0})
    end

    test "atom keys behave the same", %{est: est} do
      {:ok, _} = EstimationEngine.create_epic(%{estimation_id: est.id, name: "A", position: 5})

      assert {:ok, %{position: 6}} =
               EstimationEngine.create_epic(%{estimation_id: est.id, name: "N"})
    end

    test "other estimations do not count", %{est: est, user: user} do
      other = estimation_fixture(project_fixture(nil, user))
      {:ok, _} = epic(other, %{"position" => 9})
      assert {:ok, %{position: 0}} = epic(est, %{})
    end
  end

  describe "create_task/1" do
    setup %{est: est}, do: %{epic: epic_fixture(est), other: epic_fixture(est)}

    test "appends after the highest sibling", %{epic: epic} do
      {:ok, _} = task(epic, %{"position" => 0})
      {:ok, _} = task(epic, %{"position" => 5})
      assert {:ok, %{position: 6}} = task(epic, %{})
    end

    test "first is 0; siblings in another epic do not count", %{epic: epic, other: other} do
      {:ok, _} = task(other, %{"position" => 7})
      assert {:ok, %{position: 0}} = task(epic, %{})
    end

    test "explicit 0 is honoured", %{epic: epic} do
      {:ok, _} = task(epic, %{"position" => 3})
      assert {:ok, %{position: 0}} = task(epic, %{"position" => 0})
    end

    test "atom keys behave the same", %{epic: epic} do
      {:ok, _} = EstimationEngine.create_task(%{epic_id: epic.id, name: "A", position: 5})
      assert {:ok, %{position: 6}} = EstimationEngine.create_task(%{epic_id: epic.id, name: "N"})
    end
  end

  describe "create_task_with_estimates/3" do
    setup %{est: est}, do: %{epic: epic_fixture(est), other: epic_fixture(est)}

    test "appends after the highest sibling", %{epic: epic} do
      {:ok, _} = task_with_estimates(epic, %{"position" => 5})
      assert {:ok, %{position: 6}} = task_with_estimates(epic, %{})
    end

    test "first is 0; siblings in another epic do not count", %{epic: epic, other: other} do
      {:ok, _} = task_with_estimates(other, %{"position" => 9})
      assert {:ok, %{position: 0}} = task_with_estimates(epic, %{})
      assert {:ok, %{position: 1}} = task_with_estimates(epic, %{})
    end

    test "explicit 0 is honoured", %{epic: epic} do
      {:ok, _} = task_with_estimates(epic, %{"position" => 3})
      assert {:ok, %{position: 0}} = task_with_estimates(epic, %{"position" => 0})
    end
  end

  describe "create_role/1" do
    test "appends after the highest sibling", %{est: est} do
      {:ok, _} = role(est, %{"position" => 0})
      {:ok, _} = role(est, %{"position" => 5})
      assert {:ok, %{position: 6}} = role(est, %{})
    end

    test "first is 0, nil is absent", %{est: est} do
      assert {:ok, %{position: 0}} = role(est, %{})
      assert {:ok, %{position: 1}} = role(est, %{"position" => nil})
    end

    test "explicit 0 is honoured", %{est: est} do
      {:ok, _} = role(est, %{"position" => 3})
      assert {:ok, %{position: 0}} = role(est, %{"position" => 0})
    end

    test "atom keys behave the same", %{est: est} do
      {:ok, _} =
        EstimationEngine.create_role(%{
          estimation_id: est.id,
          name: "A",
          abbreviation: "A",
          position: 5
        })

      assert {:ok, %{position: 6}} =
               EstimationEngine.create_role(%{
                 estimation_id: est.id,
                 name: "B",
                 abbreviation: "B"
               })
    end
  end
end
