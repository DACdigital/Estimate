defmodule EstimateWeb.EstimatorLive.AiEnhanceOutcomesTest do
  # Outcomes of the AI "Enhance with AI" action in the estimator, through the
  # `:ai_enhancer` seam (Application env, hence async: false): provider error, success
  # followed by saving the enhanced text, the action hidden without an API key, and a
  # forged event from a viewer.
  #
  # (The "crashing provider", "AI not configured" and loading-state paths are in
  # ai_enhance_test.exs.)
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}

  alias Estimate.EstimationEngine
  alias Estimate.Portfolio

  defmodule RefusingAI do
    # provider answers with an error tuple
    def enhance_description(_key, _model, _prompt, _name, _desc), do: {:error, "rate limited"}
  end

  defmodule RewritingAI do
    # tells the test it was called, with the exact arguments the page passed on
    def enhance_description(key, model, prompt, name, desc) do
      send(
        :persistent_term.get(:ai_outcomes_test_pid),
        {:enhancer_called, key, model, prompt, name, desc}
      )

      {:ok, "Polished: " <> desc}
    end
  end

  defp assigns(lv), do: :sys.get_state(lv.pid).socket.assigns

  setup do
    prev = Application.get_env(:estimate, :ai_enhancer)

    on_exit(fn ->
      if is_nil(prev),
        do: Application.delete_env(:estimate, :ai_enhancer),
        else: Application.put_env(:estimate, :ai_enhancer, prev)
    end)

    :persistent_term.put(:ai_outcomes_test_pid, self())
    on_exit(fn -> :persistent_term.erase(:ai_outcomes_test_pid) end)

    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    est = estimation_fixture(project)
    %{owner: owner, org: org, project: project, est: est}
  end

  defp with_key(org) do
    {:ok, org} =
      Estimate.Organizations.update_ai_settings(org, %{
        "openrouter_api_key" => "sk-or-test-key-123456",
        "openrouter_model" => "acme/model-1",
        "openrouter_system_prompt" => "Be brief."
      })

    org
  end

  defp estimator_path(ctx),
    do: ~p"/org/#{ctx.org.id}/projects/#{ctx.project.id}/estimations/#{ctx.est.id}/estimator"

  test "a provider error is shown as a flash and the loading state is cleared", ctx do
    with_key(ctx.org)
    Application.put_env(:estimate, :ai_enhancer, RefusingAI)
    {:ok, lv, _} = live(log_in_user(ctx.conn, ctx.owner), estimator_path(ctx))
    render_click(lv, "add_epic", %{})

    render_click(lv, "ai_enhance_description", %{
      "description" => "hello",
      "name" => "E",
      "target" => "epic"
    })

    assert render_async(lv) =~ "AI error: rate limited"
    assert assigns(lv).ai_loading == nil
    refute_push_event(lv, "ai_set_description", _)
  end

  test "a key removed while the estimator is open is not used: AI not configured", ctx do
    org = with_key(ctx.org)
    Application.put_env(:estimate, :ai_enhancer, RewritingAI)
    {:ok, lv, _} = live(log_in_user(ctx.conn, ctx.owner), estimator_path(ctx))
    render_click(lv, "add_epic", %{})

    # behind the open page's back: its current_organization still holds the key
    {:ok, _} = Estimate.Organizations.clear_ai_key(Estimate.Repo.reload!(org))

    html =
      render_click(lv, "ai_enhance_description", %{
        "description" => "hello",
        "name" => "E",
        "target" => "epic"
      })

    assert html =~ "AI not configured"
    assert assigns(lv).ai_loading == nil
    refute_receive {:enhancer_called, _, _, _, _, _}, 100
  end

  test "success: the page passes the org's key, model and prompt, and the enhanced text saves with the epic",
       ctx do
    with_key(ctx.org)
    Application.put_env(:estimate, :ai_enhancer, RewritingAI)
    {:ok, lv, _} = live(log_in_user(ctx.conn, ctx.owner), estimator_path(ctx))
    render_click(lv, "add_epic", %{})

    render_click(lv, "ai_enhance_description", %{
      "description" => "rough notes",
      "name" => "Auth",
      "target" => "epic[description]"
    })

    assert_receive {:enhancer_called, "sk-or-test-key-123456", "acme/model-1", "Be brief.",
                    "Auth", "rough notes"},
                   1_000

    render_async(lv)
    assert_push_event(lv, "ai_set_description", %{text: enhanced, target: "epic[description]"})
    assert enhanced == "Polished: rough notes"
    assert assigns(lv).ai_loading == nil

    # the hook puts the text into the textarea; saving the form persists it
    lv
    |> form("#epic-form", %{"epic" => %{"name" => "Auth", "description" => enhanced}})
    |> render_submit()

    [epic] = EstimationEngine.get_estimation!(ctx.est.id, ctx.org.id).epics
    assert epic.name == "Auth"
    assert epic.description == "Polished: rough notes"
  end

  test "the enhance button is offered only when the organization has an API key", ctx do
    # without a key
    {:ok, lv, _} = live(log_in_user(ctx.conn, ctx.owner), estimator_path(ctx))
    render_click(lv, "add_epic", %{})
    assert has_element?(lv, "#epic-form")
    refute has_element?(lv, "#ai-enhance-epic")

    # with a key
    with_key(ctx.org)
    {:ok, lv, _} = live(log_in_user(ctx.conn, ctx.owner), estimator_path(ctx))
    render_click(lv, "add_epic", %{})
    assert has_element?(lv, "#ai-enhance-epic")
    assert has_element?(lv, "#ai-enhance-epic[phx-hook=AiEnhance]")
  end

  test "a viewer's forged ai_enhance_description is refused and the provider is never called",
       ctx do
    with_key(ctx.org)
    Application.put_env(:estimate, :ai_enhancer, RewritingAI)

    viewer = user_fixture()
    _ = membership_fixture(viewer, ctx.org, "member")
    {:ok, _} = Portfolio.add_collaborator(ctx.project.id, viewer.id, "viewer")

    {:ok, lv, _} = live(log_in_user(ctx.conn, viewer), estimator_path(ctx))

    html =
      render_click(lv, "ai_enhance_description", %{
        "description" => "x",
        "name" => "E",
        "target" => "epic"
      })

    assert html =~ "You don&#39;t have edit access"
    assert assigns(lv).ai_loading == nil
    refute_receive {:enhancer_called, _, _, _, _, _}, 100
  end
end
