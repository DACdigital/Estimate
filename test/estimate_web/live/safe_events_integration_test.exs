defmodule EstimateWeb.SafeEventsIntegrationTest do
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog
  import EstimateWeb.EstimatorLiveHelpers

  alias Estimate.Organizations.Currencies
  alias Estimate.Repo
  alias EstimateWeb.TestSupport.{SafeEventsBareLive, SafeEventsDeepLive, SafeEventsOwnHeadLive}

  describe "estimator" do
    setup :setup_estimator

    test "an unknown event is ignored", %{lv: lv} do
      log = capture_log(fn -> render_hook(lv, "no_such_event", %{"x" => "secret-val"}) end)

      assert log =~ "no_such_event"
      refute log =~ "secret-val"
      assert render(lv) =~ "T-one"
    end

    test "an event with a missing required key is ignored", %{
      lv: lv,
      task1: task,
      est: est,
      org: org
    } do
      log = capture_log(fn -> render_hook(lv, "edit_task", %{}) end)

      assert log =~ "no clause of EstimateWeb.EstimatorLive.Tasks.edit_task/2 matched"

      assert render(lv) =~ "T-one"

      assert Enum.any?(refetch(est, org).epics, fn e ->
               Enum.any?(e.tasks, &(&1.id == task.id))
             end)
    end
  end

  describe "currencies settings" do
    setup :register_and_log_in_org_owner

    test "unknown and malformed events are ignored", %{conn: conn, org: org} do
      [_main, eur | _] = Currencies.list_currencies(org.id)
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      capture_log(fn ->
        render_hook(lv, "no_such_event", %{})
        render_hook(lv, "confirm_delete", %{})
      end)

      assert render(lv) =~ eur.code
      assert Repo.get(Estimate.Accounts.Currency, eur.id)
    end
  end

  describe "test-only LiveViews" do
    test "a deeper FunctionClauseError still crashes the view" do
      Process.flag(:trap_exit, true)
      {:ok, view, _} = live_isolated(Phoenix.ConnTest.build_conn(), SafeEventsDeepLive)

      result =
        try do
          capture_log(fn -> render_hook(view, "deep", %{"a" => 1}) end)
          :survived
        catch
          :exit, _ -> :crashed
        end

      assert result == :crashed
    end

    test "a mismatch in the view's own handle_event/3 logs a readable head" do
      {:ok, view, _} = live_isolated(Phoenix.ConnTest.build_conn(), SafeEventsOwnHeadLive)

      log = capture_log(fn -> render_hook(view, "unknown", %{"x" => 1}) end)

      assert log =~ "SafeEventsOwnHeadLive.handle_event/3 matched"
      refute log =~ "overridable"
      assert has_element?(view, "#own-head")
    end

    test "a module without handle_event/3 ignores events" do
      {:ok, view, _} = live_isolated(Phoenix.ConnTest.build_conn(), SafeEventsBareLive)

      capture_log(fn -> render_hook(view, "anything", %{}) end)
      assert has_element?(view, "#bare")
    end
  end
end
