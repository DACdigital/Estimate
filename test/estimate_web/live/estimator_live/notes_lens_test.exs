defmodule EstimateWeb.EstimatorLive.NotesLensTest do
  @moduledoc """
  The notes lens: notes are always rendered; the mode is a `JS` command on the
  scope, selection and pinning are classes set by the `.NotesLens` hook from
  `data-lens-row` / `data-lens-pin` markers. LiveViewTest cannot run JS or CSS,
  so these tests pin the rendered structure and the exact commands.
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
  @hook "EstimateWeb.EstimatorLive.Components.EstimationTable.NotesLens"

  setup ctx do
    ctx = setup_estimator(ctx)
    {:ok, _} = EstimationEngine.update_task(ctx.task1, %{description: @note})
    {:ok, lv, _html} = live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))
    Map.put(ctx, :lv, lv)
  end

  defp query(lv, selector),
    do: lv |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)

  defp attr(lv, selector, name), do: lv |> query(selector) |> LazyHTML.attribute(name)

  # The task row of `task` is a lens row without its own binding, and its
  # note's pin is marked for the hook, not bound to an event.
  defp assert_lens_markup(lv, task) do
    assert has_element?(lv, "#task-#{task.id}[data-lens-row]")
    assert attr(lv, "#task-#{task.id}", "phx-click") == []
    assert has_element?(lv, "#pin-#{task.id}[data-lens-pin]")
    assert attr(lv, "#pin-#{task.id}", "phx-click") == []
  end

  test "the notes scope holds the mode switch and the grid, default lens", ctx do
    assert has_element?(ctx.lv, "#estimator-notes-scope[data-notes=lens] #notes-mode")
    assert has_element?(ctx.lv, "#estimator-notes-scope[data-notes=lens] #epics-container")
  end

  test "each mode button only sets data-notes on the scope", ctx do
    for mode <- ~w(off lens all) do
      [json] = attr(ctx.lv, "#notes-mode-#{mode}", "phx-click")

      assert Jason.decode!(json) == [
               ["set_attr", %{"attr" => ["data-notes", mode], "to" => "#estimator-notes-scope"}]
             ]
    end
  end

  test "one NotesLens hook element wraps the grid", ctx do
    assert ctx.lv |> query("[phx-hook='#{@hook}']") |> Enum.count() == 1
    assert has_element?(ctx.lv, "#estimation-grid[phx-hook='#{@hook}'] #epics-container")
  end

  test "a note is rendered without switching any mode on, with a pin", ctx do
    # Exact text: the note is white-space: pre-line, so stray template
    # whitespace around it would show as blank lines.
    assert ctx.lv |> query("#note-#{ctx.task1.id} p") |> LazyHTML.text() == @note
    assert_lens_markup(ctx.lv, ctx.task1)
  end

  test "the name block grows with a wrapped name and the note text spans the lane", ctx do
    row = "#task-#{ctx.task1.id}"
    # natural height (min-h-8), never a fixed h-8 line the name could overflow
    assert has_element?(ctx.lv, "#{row} .min-h-8.py-1\\.5 #task-name-#{ctx.task1.id}")
    refute has_element?(ctx.lv, "#{row} .h-8 #task-name-#{ctx.task1.id}")
    # the lane comes after the name block, so it always starts below it
    assert has_element?(ctx.lv, "#{row} .min-h-8 + .lens-lane #note-#{ctx.task1.id}")
    # the text box takes the lane's remaining width (fade at the lane's edge)
    assert has_element?(ctx.lv, "#note-#{ctx.task1.id} > .lens-body.flex-1.min-w-0 > p")
    # neutral pinned pin, no theme-accent colours in the row
    assert has_element?(
             ctx.lv,
             "#pin-#{ctx.task1.id}.group-\\[\\.lens-pinned\\]\\:text-base-content\\/80"
           )

    refute ctx.lv |> element(row) |> render() =~ "primary"
  end

  test "a task with a blank or nil note renders no note and no pin", ctx do
    # A changeset casts "  " to nil, so write the blank note directly.
    {1, _} =
      Repo.update_all(from(t in Task, where: t.id == ^ctx.task1.id), set: [description: "  "])

    {:ok, lv, _html} = live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))

    for task <- [ctx.task1, ctx.task2] do
      assert has_element?(lv, "#task-#{task.id}[data-lens-row]")
      refute has_element?(lv, "#note-#{task.id}")
      refute has_element?(lv, "#pin-#{task.id}")
    end
  end

  test "only task rows are lens rows", ctx do
    assert has_element?(ctx.lv, "#epic-#{ctx.epic.id}")
    refute has_element?(ctx.lv, "#epic-#{ctx.epic.id}[data-lens-row]")
    refute has_element?(ctx.lv, "[id$='-subtotal'][data-lens-row]")
    assert ctx.lv |> query("[data-lens-row]") |> Enum.count() == 2
  end

  test "an hours cell keeps its plain binding and still starts editing", ctx do
    key = "#{ctx.task1.id}-#{ctx.role.id}"
    selector = "#task-#{ctx.task1.id} button[phx-value-key='#{key}']"

    assert attr(ctx.lv, selector, "phx-click") == ["edit_estimate"]
    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#hours-#{key}")
  end

  test "the task name keeps its plain binding and still opens the task dialog", ctx do
    selector = "#task-name-#{ctx.task1.id}"

    assert attr(ctx.lv, selector, "phx-click") == ["edit_task"]
    assert attr(ctx.lv, selector, "phx-value-id") == [ctx.task1.id]
    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#task-modal")
  end

  test "delete keeps its plain binding and still asks for confirmation", ctx do
    selector = "#delete-task-#{ctx.task1.id}"

    assert attr(ctx.lv, selector, "phx-click") == ["confirm_delete_task"]
    assert attr(ctx.lv, selector, "phx-value-id") == [ctx.task1.id]
    ctx.lv |> element(selector) |> render_click()
    assert has_element?(ctx.lv, "#delete-task-modal")
  end

  test "a viewer sees notes, pins, lens rows and the hook", ctx do
    {_u, {:ok, vlv, _}} = mount_as("viewer", ctx)
    assert has_element?(vlv, "#note-#{ctx.task1.id}")
    assert has_element?(vlv, "#estimation-grid[phx-hook='#{@hook}']")
    assert_lens_markup(vlv, ctx.task1)
  end

  test "a forged toggle_descriptions event changes nothing", ctx do
    before = render(ctx.lv)

    assert capture_log(fn -> render_click(ctx.lv, "toggle_descriptions", %{}) end) =~
             ~s(ignored unhandled event "toggle_descriptions")

    assert render(ctx.lv) == before
  end

  test "a row re-rendered after an hours save still renders its note and lens markers", ctx do
    render_click(ctx.lv, "edit_estimate", %{"key" => "#{ctx.task1.id}-#{ctx.role.id}"})

    render_click(ctx.lv, "save_estimate", %{
      "task-id" => ctx.task1.id,
      "role-id" => ctx.role.id,
      "value" => "3"
    })

    assert ctx.lv |> element("#note-#{ctx.task1.id}") |> render() =~ "First line"
    assert_lens_markup(ctx.lv, ctx.task1)
  end
end
