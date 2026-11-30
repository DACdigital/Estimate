defmodule EstimateWeb.EstimatorLive.OutOfRangeDecimalTest do
  # A stored 1E+40 (written past the changeset bounds) must not crash the page.
  use EstimateWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import EstimateWeb.EstimatorLiveHelpers

  alias Estimate.EstimationEngine.{EstimationRole, TaskEstimate}
  alias Estimate.Repo

  setup :setup_estimator

  defp remount(ctx) do
    live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))
  end

  test "task estimate with hours 1E+40 still mounts and renders", ctx do
    Repo.insert!(%TaskEstimate{
      task_id: ctx.task1.id,
      estimation_role_id: ctx.role.id,
      hours: Decimal.new(1)
    })

    {1, _} =
      Repo.update_all(from(te in TaskEstimate, where: te.task_id == ^ctx.task1.id),
        set: [hours: Decimal.new("1E+40")]
      )

    assert {:ok, lv, _html} = remount(ctx)
    assert has_element?(lv, "#priority-filter")
  end

  test "role with hourly_rate 1E+40 (and an estimate) still mounts and renders", ctx do
    Repo.insert!(%TaskEstimate{
      task_id: ctx.task1.id,
      estimation_role_id: ctx.role.id,
      hours: Decimal.new(8)
    })

    {1, _} =
      Repo.update_all(from(r in EstimationRole, where: r.id == ^ctx.role.id),
        set: [hourly_rate: Decimal.new("1E+40")]
      )

    assert {:ok, lv, _html} = remount(ctx)
    assert has_element?(lv, "#priority-filter")
  end
end
