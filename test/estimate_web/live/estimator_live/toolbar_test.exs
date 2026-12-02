defmodule EstimateWeb.EstimatorLive.ToolbarTest do
  @moduledoc """
  The grouped toolbar above the grid. LiveViewTest cannot run JS or CSS, so
  these tests pin the rendered structure and the exact `JS` commands.
  """
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import EstimateWeb.EstimatorLiveHelpers

  setup :setup_estimator

  defp query(lv, selector),
    do: lv |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)

  defp attr(lv, selector, name), do: lv |> query(selector) |> LazyHTML.attribute(name)

  defp priority_button(p), do: "#priority-filter button[phx-value-priority=#{p}]"

  test "view controls sit left in order, actions right", ctx do
    assert attr(ctx.lv, "#estimator-toolbar > #toolbar-view > *", "id") ==
             ["notes-mode", "priority-filter", "toggle-all-in-rates"]

    assert attr(ctx.lv, "#estimator-toolbar > #toolbar-actions > *", "id") ==
             ["more-actions-wrap", "add-epic"]

    assert has_element?(ctx.lv, "#toolbar-actions #more-actions")
    assert has_element?(ctx.lv, "#toolbar-actions #more-actions-menu")
  end

  test "notes switch labels", ctx do
    for {mode, label} <- [off: "Off", lens: "Lens", all: "All"] do
      assert has_element?(ctx.lv, "#notes-mode-#{mode}", label)
    end

    assert has_element?(ctx.lv, ~s(#notes-mode-all[title="All notes open"]))
    refute has_element?(ctx.lv, "#notes-mode-all", "All open")
  end

  test "priority toggles expose and flip aria-pressed", ctx do
    for p <- ~w(must should could wont) do
      assert has_element?(ctx.lv, priority_button(p) <> "[aria-pressed=true]")
    end

    ctx.lv |> element(priority_button("wont")) |> render_click()

    assert has_element?(ctx.lv, priority_button("wont") <> "[aria-pressed=false]")
    assert has_element?(ctx.lv, priority_button("must") <> "[aria-pressed=true]")
    assert MapSet.size(assigns(ctx.lv).enabled_priorities) == 3
  end

  test "all-in rates is a switch", ctx do
    assert has_element?(ctx.lv, "#toggle-all-in-rates[role=switch][aria-checked=false]")

    ctx.lv |> element("#toggle-all-in-rates") |> render_click()

    assert has_element?(ctx.lv, "#toggle-all-in-rates[role=switch][aria-checked=true]")
    assert assigns(ctx.lv).show_all_in_rates
  end

  test "the more menu is hidden, toggled by the button, closed by click-away and Escape", ctx do
    assert [style] = attr(ctx.lv, "#more-actions-menu", "style")
    assert style =~ "display: none"

    assert [toggle] = attr(ctx.lv, "#more-actions", "phx-click")
    assert [["toggle", %{"to" => "#more-actions-menu"}]] = Jason.decode!(toggle)

    for name <- ["phx-click-away", "phx-window-keydown"] do
      assert [json] = attr(ctx.lv, "#more-actions-wrap", name)
      assert [["hide", %{"to" => "#more-actions-menu"}]] = Jason.decode!(json)
    end

    assert attr(ctx.lv, "#more-actions-wrap", "phx-key") == ["Escape"]
    assert attr(ctx.lv, "#more-actions", "aria-label") == ["More actions"]
    assert attr(ctx.lv, "#more-actions", "aria-haspopup") == ["menu"]
  end

  test "menu items hide the menu and push their event", ctx do
    for {id, event} <- [
          {"copy-json", "copy_json"},
          {"save-as-template", "open_save_as_template"}
        ] do
      assert has_element?(ctx.lv, "#more-actions-menu ##{id}[role=menuitem]")
      assert [json] = attr(ctx.lv, "##{id}", "phx-click")

      assert [["hide", %{"to" => "#more-actions-menu"}], ["push", %{"event" => ^event}]] =
               Jason.decode!(json)
    end

    assert has_element?(ctx.lv, "#copy-json", "Copy JSON")
    assert has_element?(ctx.lv, "#save-as-template", "Save as template")
  end

  test "Copy JSON from the menu still pushes the clipboard event", ctx do
    ctx.lv |> element("#copy-json") |> render_click()
    assert_push_event(ctx.lv, "copy_to_clipboard", %{text: _})
  end

  test "Save as template from the menu opens the dialog", ctx do
    ctx.lv |> element("#save-as-template") |> render_click()
    assert assigns(ctx.lv).modal == :save_template
  end

  test "Add epic is the strong button", ctx do
    assert has_element?(ctx.lv, "#add-epic[phx-click=add_epic]", "Add epic")
  end

  test "a viewer sees the view controls and Copy JSON only", ctx do
    {_u, {:ok, vlv, _}} = mount_as("viewer", ctx)

    for id <- ~w(notes-mode priority-filter toggle-all-in-rates more-actions copy-json) do
      assert has_element?(vlv, "##{id}")
    end

    refute has_element?(vlv, "#add-epic")
    refute has_element?(vlv, "#save-as-template")
  end

  test "the old standalone controls are gone", ctx do
    html = render(ctx.lv)
    refute html =~ "Save as Template"
    refute html =~ "Add Epic"
    refute has_element?(ctx.lv, "#toggle-all-in-rates .hero-check")
  end
end
