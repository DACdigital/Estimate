defmodule EstimateWeb.EstimatorLive.NotesLensTest do
  @moduledoc """
  The notes lens: notes are always rendered; mode, selection and pinning are
  browser-side `JS` commands. LiveViewTest cannot run `JS` or CSS, so these
  tests pin the rendered structure and the exact commands.
  """
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog
  import EstimateWeb.EstimatorLiveHelpers

  import Ecto.Query

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.Task
  alias Estimate.Repo

  @note "First line of the note\nsecond line"

  setup ctx do
    ctx = setup_estimator(ctx)
    {:ok, _} = EstimationEngine.update_task(ctx.task1, %{description: @note})
    {:ok, lv, _html} = live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))
    Map.put(ctx, :lv, lv)
  end

  defp click_ops(lv, selector) do
    lv
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("phx-click")
    |> then(fn [json] -> Jason.decode!(json) end)
  end

  defp select_ops(task),
    do: [
      ["remove_class", %{"names" => ["lens-open"], "to" => "#epics-container > tr.lens-open"}],
      ["add_class", %{"names" => ["lens-open"], "to" => "#task-#{task.id}"}]
    ]

  defp pin_ops(task),
    do: [["toggle_class", %{"names" => ["lens-pinned"], "to" => "#task-#{task.id}"}]]

  test "the notes scope holds the mode switch and the grid, default lens", ctx do
    assert has_element?(ctx.lv, "#estimator-notes-scope[data-notes=lens] #notes-mode")
    assert has_element?(ctx.lv, "#estimator-notes-scope[data-notes=lens] #epics-container")
  end

  test "each mode button only sets data-notes on the scope", ctx do
    for mode <- ~w(off lens all) do
      assert click_ops(ctx.lv, "#notes-mode-#{mode}") == [
               ["set_attr", %{"attr" => ["data-notes", mode], "to" => "#estimator-notes-scope"}]
             ]
    end
  end

  test "a note is rendered without switching any mode on, with a pin", ctx do
    # Exact text: the note is white-space: pre-line, so stray template
    # whitespace around it would show as blank lines.
    assert ctx.lv
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query("#note-#{ctx.task1.id} p")
           |> LazyHTML.text() == @note

    assert click_ops(ctx.lv, "#pin-#{ctx.task1.id}") == pin_ops(ctx.task1)
  end

  test "a task with a blank or nil note renders no note and no pin", ctx do
    # A changeset casts "  " to nil, so write the blank note directly.
    {1, _} =
      Repo.update_all(from(t in Task, where: t.id == ^ctx.task1.id), set: [description: "  "])

    {:ok, lv, _html} = live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))

    for task <- [ctx.task1, ctx.task2] do
      refute has_element?(lv, "#note-#{task.id}")
      refute has_element?(lv, "#pin-#{task.id}")
    end
  end

  test "a click anywhere in a task row selects it", ctx do
    assert click_ops(ctx.lv, "#task-#{ctx.task1.id}") == select_ops(ctx.task1)
  end

  test "an hours cell selects its row and still starts editing", ctx do
    key = "#{ctx.task1.id}-#{ctx.role.id}"
    selector = "#task-#{ctx.task1.id} button[phx-click*='#{key}']"

    assert click_ops(ctx.lv, selector) ==
             select_ops(ctx.task1) ++
               [["push", %{"event" => "edit_estimate", "value" => %{"key" => key}}]]

    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#hours-#{key}")
  end

  test "the task name selects its row and still opens the task dialog", ctx do
    selector = "#task-name-#{ctx.task1.id}"

    assert click_ops(ctx.lv, selector) ==
             select_ops(ctx.task1) ++
               [["push", %{"event" => "edit_task", "value" => %{"id" => ctx.task1.id}}]]

    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#task-modal")
  end

  test "delete selects its row and still asks for confirmation", ctx do
    selector = "#delete-task-#{ctx.task1.id}"

    assert click_ops(ctx.lv, selector) ==
             select_ops(ctx.task1) ++
               [["push", %{"event" => "confirm_delete_task", "value" => %{"id" => ctx.task1.id}}]]

    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#delete-task-modal")
  end

  test "a viewer sees notes, pins and the row select command", ctx do
    {_u, {:ok, vlv, _}} = mount_as("viewer", ctx)
    assert has_element?(vlv, "#note-#{ctx.task1.id}")
    assert click_ops(vlv, "#pin-#{ctx.task1.id}") == pin_ops(ctx.task1)
    assert click_ops(vlv, "#task-#{ctx.task1.id}") == select_ops(ctx.task1)
  end

  test "a forged toggle_descriptions event changes nothing", ctx do
    before = render(ctx.lv)

    assert capture_log(fn -> render_click(ctx.lv, "toggle_descriptions", %{}) end) =~
             ~s(ignored unhandled event "toggle_descriptions")

    assert render(ctx.lv) == before
  end

  test "a re-streamed row keeps its note, pin and commands", ctx do
    render_click(ctx.lv, "edit_estimate", %{"key" => "#{ctx.task1.id}-#{ctx.role.id}"})

    render_click(ctx.lv, "save_estimate", %{
      "task-id" => ctx.task1.id,
      "role-id" => ctx.role.id,
      "value" => "3"
    })

    assert ctx.lv |> element("#note-#{ctx.task1.id}") |> render() =~ "First line"
    assert click_ops(ctx.lv, "#pin-#{ctx.task1.id}") == pin_ops(ctx.task1)
    assert click_ops(ctx.lv, "#task-#{ctx.task1.id}") == select_ops(ctx.task1)
  end
end
