defmodule EstimateWeb.SafeEventsComponentTest do
  # async: false because the assertions capture the global Logger output.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias EstimateWeb.TestSupport.SafeEventsComponentLive

  @endpoint EstimateWeb.Endpoint

  defp mount_view do
    {:ok, view, _html} = live_isolated(Phoenix.ConnTest.build_conn(), SafeEventsComponentLive)
    view
  end

  defp last(view) do
    view
    |> element("#cmp-last")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  test "a known event with its keys reaches the component's own clause" do
    view = mount_view()

    view |> element("#cmp-known") |> render_click()

    assert last(view) == "7"
  end

  test "an unknown event is ignored and logged by name and keys" do
    view = mount_view()

    log = capture_log(fn -> view |> element("#cmp-unknown") |> render_click() end)

    assert log =~ "SafeEventsComponent ignored unhandled event \"no_such_event\""
    assert log =~ ~s(keys=["id"])
    assert last(view) == "none"
  end

  test "an event whose required key is missing is ignored and the component keeps its state" do
    view = mount_view()
    view |> element("#cmp-known") |> render_click()

    log = capture_log(fn -> view |> element("#cmp-missing-key") |> render_click() end)

    assert log =~ "SafeEventsComponent.handle_event/3 matched"
    refute log =~ "overridable"
    assert last(view) == "7"
  end

  test "a FunctionClauseError deeper than the handler's own head still crashes the view" do
    Process.flag(:trap_exit, true)
    view = mount_view()

    result =
      try do
        capture_log(fn -> view |> element("#cmp-deep") |> render_click() end)
        :survived
      catch
        :exit, _ -> :crashed
      end

    assert result == :crashed
  end
end
