defmodule EstimateWeb.SettingsLive.AiTest do
  # async: false — (1) the model list lives in the named, global ETS table
  # :openrouter_models, and (2) the OpenRouter calls are made by the LiveView
  # process (and, for key info, by an assign_async task started during mount,
  # i.e. BEFORE a test could call Req.Test.allow/3), so Req.Test runs in shared
  # mode, which needs a non-async module.
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.AccessHelpers
  import Estimate.AccountsFixtures

  alias Estimate.Organizations
  alias Estimate.Repo

  @plaintext "sk-or-test-0123456789abcdef"

  setup {Req.Test, :set_req_test_to_shared}
  setup :register_and_log_in_org_owner

  setup do
    if :ets.info(:openrouter_models) != :undefined, do: :ets.delete(:openrouter_models)
    :ok
  end

  defp ai_path(org), do: ~p"/org/#{org.id}/settings/ai"

  defp stub_openrouter(opts \\ []) do
    models = Keyword.get(opts, :models, [])
    key_status = Keyword.get(opts, :key_status, 200)
    usage = Keyword.get(opts, :usage, 1.25)
    models_status = Keyword.get(opts, :models_status, 200)

    Req.Test.stub(Estimate.HTTP, fn conn ->
      case conn.request_path do
        "/api/v1/models" ->
          conn |> Plug.Conn.put_status(models_status) |> Req.Test.json(%{"data" => models})

        "/api/v1/key" ->
          conn
          |> Plug.Conn.put_status(key_status)
          |> Req.Test.json(%{"data" => %{"usage" => usage}})
      end
    end)
  end

  defp model(id, name, ctx), do: %{"id" => id, "name" => name, "context_length" => ctx}

  defp save_form(lv, params),
    do: lv |> form("#ai-settings-form", %{"ai" => params}) |> render_submit()

  defp store_key(org, key \\ @plaintext) do
    {:ok, org} = Organizations.update_ai_settings(org, %{"openrouter_api_key" => key})
    org
  end

  describe "admin" do
    test "saves key, model and prompt; the key is stored encrypted and shown masked", %{
      conn: conn,
      org: org
    } do
      stub_openrouter()
      {:ok, lv, html} = live(conn, ai_path(org))
      assert html =~ "sk-or-..."
      refute html =~ "Connected"

      html =
        save_form(lv, %{
          "openrouter_api_key" => @plaintext,
          "openrouter_model" => "acme/model-x",
          "openrouter_system_prompt" => "Be terse."
        })

      assert html =~ "AI settings saved"
      # the placeholder switches to the "replace" wording once a key is stored
      assert html =~ "Paste new key to replace"

      saved = Repo.reload!(org)
      assert saved.openrouter_model == "acme/model-x"
      assert saved.openrouter_system_prompt == "Be terse."
      assert is_binary(saved.encrypted_openrouter_api_key)
      refute saved.encrypted_openrouter_api_key == @plaintext
      refute String.contains?(saved.encrypted_openrouter_api_key, @plaintext)
      assert Organizations.get_decrypted_api_key(saved) == @plaintext

      # the verification runs asynchronously and renders the usage + masked key
      html = render_async(lv)
      assert html =~ "Connected"
      assert html =~ "$1.2500"
      refute html =~ @plaintext
    end

    test "an invalid key is reported as invalid", %{conn: conn, org: org} do
      org = store_key(org)
      stub_openrouter(key_status: 401)

      {:ok, lv, _} = live(conn, ai_path(org))
      html = render_async(lv)

      assert html =~ "Invalid key"
      refute html =~ "Connected"
    end

    test "a key whose usage is not reported shows zero usage", %{conn: conn, org: org} do
      org = store_key(org)
      stub_openrouter(usage: nil)

      {:ok, lv, _} = live(conn, ai_path(org))

      assert render_async(lv) =~ "$0.0000"
    end

    test "a stored key is verified on mount and the usage is shown", %{conn: conn, org: org} do
      org = store_key(org)
      stub_openrouter(usage: 3)

      {:ok, lv, _} = live(conn, ai_path(org))
      html = render_async(lv)

      assert html =~ "Connected"
      assert html =~ "$3.0000"
    end

    test "leaving the key field blank keeps the stored secret (ciphertext untouched)", %{
      conn: conn,
      org: org
    } do
      org = store_key(org)
      before = Repo.reload!(org)
      stub_openrouter()

      {:ok, lv, html} = live(conn, ai_path(org))
      # The only wording the page offers about the stored key is "replace".
      assert html =~ "Paste new key to replace"

      html =
        save_form(lv, %{
          "openrouter_api_key" => "",
          "openrouter_model" => "other/model",
          "openrouter_system_prompt" => ""
        })

      assert html =~ "AI settings saved"

      after_save = Repo.reload!(org)
      assert after_save.openrouter_model == "other/model"
      assert after_save.encrypted_openrouter_api_key == before.encrypted_openrouter_api_key
      assert after_save.openrouter_api_key_nonce == before.openrouter_api_key_nonce
      assert after_save.openrouter_key_version == before.openrouter_key_version
      assert Organizations.get_decrypted_api_key(after_save) == @plaintext
    end

    test "pasting a new key replaces the stored one", %{conn: conn, org: org} do
      org = store_key(org)
      before = Repo.reload!(org)
      stub_openrouter()

      {:ok, lv, _} = live(conn, ai_path(org))
      save_form(lv, %{"openrouter_api_key" => "sk-or-replacement-key"})

      after_save = Repo.reload!(org)
      refute after_save.encrypted_openrouter_api_key == before.encrypted_openrouter_api_key
      assert Organizations.get_decrypted_api_key(after_save) == "sk-or-replacement-key"
    end
  end

  describe "model search" do
    setup do
      stub_openrouter(
        models: [
          model("acme/alpha", "Alpha One", 1_500_000),
          model("acme/beta", "Beta Two", 32_000),
          model("zeta/gamma", nil, 512),
          model("openai/gpt-4o-mini", "GPT Mini", 128_000),
          model("nope/noctx", "No Context", nil)
        ]
      )
    end

    test "typing searches the list, selecting fills the field and closes the dropdown", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ai_path(org))

      html =
        lv |> element("input[name='ai[openrouter_model]']") |> render_keyup(%{"value" => "acme"})

      assert html =~ "Alpha One"
      assert html =~ "1M ctx"
      assert html =~ "Beta Two"
      assert html =~ "32K ctx"
      refute html =~ "zeta/gamma"

      html = lv |> element("button[phx-value-id='acme/beta']") |> render_click()
      refute html =~ "Alpha One"
      assert has_element?(lv, "input[name='ai[openrouter_model]'][value='acme/beta']")

      # the selected model is what gets saved
      save_form(lv, %{"openrouter_model" => "acme/beta"})
      assert Repo.reload!(org).openrouter_model == "acme/beta"
    end

    test "a model without a name falls back to its id; small contexts show raw count", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ai_path(org))

      html =
        lv |> element("input[name='ai[openrouter_model]']") |> render_keyup(%{"value" => "zeta"})

      assert html =~ "zeta/gamma"
      assert html =~ "512 ctx"
    end

    test "a model with unknown context length shows no context suffix", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ai_path(org))

      html =
        lv |> element("input[name='ai[openrouter_model]']") |> render_keyup(%{"value" => "nope"})

      assert html =~ "No Context"
      assert html =~ ~r{nope/noctx\s*·\s*</div>}
    end

    test "focusing a field that holds the default model searches for it; click-away closes it",
         %{conn: conn, org: org} do
      assert Repo.reload!(org).openrouter_model == "openai/gpt-4o-mini"
      {:ok, lv, _} = live(conn, ai_path(org))

      html = lv |> element("input[name='ai[openrouter_model]']") |> render_focus()
      assert html =~ "GPT Mini"
      refute html =~ "Alpha One"

      html = render_click(lv, "close_model_dropdown", %{})
      refute html =~ "GPT Mini"
    end

    test "focusing an empty field lists models (blank query)", %{conn: conn, org: org} do
      {:ok, _} =
        org |> Repo.reload!() |> Organizations.update_ai_settings(%{"openrouter_model" => ""})

      {:ok, lv, _} = live(conn, ai_path(org))

      html = lv |> element("input[name='ai[openrouter_model]']") |> render_focus()
      # blank query is searched as " ": matches models whose id/name contains a space
      assert html =~ "Alpha One"
      assert html =~ "Beta Two"
      refute html =~ "zeta/gamma"
    end

    test "focusing a field that already holds a model searches for that model", %{
      conn: conn,
      org: org
    } do
      {:ok, _} = Organizations.update_ai_settings(org, %{"openrouter_model" => "acme/beta"})
      {:ok, lv, _} = live(conn, ai_path(org))

      html = lv |> element("input[name='ai[openrouter_model]']") |> render_focus()
      assert html =~ "Beta Two"
      refute html =~ "Alpha One"
    end
  end

  describe "model search when OpenRouter fails" do
    test "typing renders no dropdown", %{conn: conn, org: org} do
      stub_openrouter(models_status: 500)
      {:ok, lv, _} = live(conn, ai_path(org))

      html =
        lv |> element("input[name='ai[openrouter_model]']") |> render_keyup(%{"value" => "acme"})

      refute html =~ "phx-click=\"select_model\""
      refute html =~ "ctx"
    end

    test "focus renders no dropdown", %{conn: conn, org: org} do
      stub_openrouter(models_status: 500)
      {:ok, lv, _} = live(conn, ai_path(org))

      html = lv |> element("input[name='ai[openrouter_model]']") |> render_focus()

      refute html =~ "phx-click=\"select_model\""
    end
  end

  describe "removing the stored key" do
    setup %{org: org} do
      test_pid = self()

      Req.Test.stub(Estimate.HTTP, fn conn ->
        send(test_pid, {:openrouter_called, conn.request_path})
        Req.Test.json(conn, %{"data" => %{"usage" => 1.25}})
      end)

      %{org: store_key(org)}
    end

    test "the remove button is shown only while a key is stored", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ai_path(org))
      assert has_element?(lv, "#remove-ai-key")

      {:ok, _} = org |> Repo.reload!() |> Organizations.clear_ai_key()
      {:ok, lv, _} = live(conn, ai_path(org))
      refute has_element?(lv, "#remove-ai-key")
    end

    test "confirming clears the key, drops the badge and makes no balance lookup", %{
      conn: conn,
      org: org
    } do
      model = Repo.reload!(org).openrouter_model
      {:ok, lv, _} = live(conn, ai_path(org))
      assert render_async(lv) =~ "Connected"
      # render_async drained the mount-time lookup, so its message is already here
      assert_received {:openrouter_called, "/api/v1/key"}

      refute has_element?(lv, "#remove-ai-key-modal")
      lv |> element("#remove-ai-key") |> render_click()
      assert has_element?(lv, "#remove-ai-key-modal")
      # asking is not removing
      assert Organizations.get_decrypted_api_key(Repo.reload!(org)) == @plaintext

      html =
        lv |> element("#remove-ai-key-modal button[phx-click=remove_ai_key]") |> render_click()

      assert html =~ "API key removed"
      assert render_async(lv) =~ "sk-or-..."

      saved = Repo.reload!(org)
      assert saved.encrypted_openrouter_api_key == nil
      assert saved.openrouter_api_key_nonce == nil
      assert saved.openrouter_key_version == 1
      assert saved.openrouter_model == model

      refute has_element?(lv, "#remove-ai-key")
      refute has_element?(lv, "#remove-ai-key-modal")
      refute render(lv) =~ "Connected"
      # the render_async above drained any lookup the removal could have started
      refute_received {:openrouter_called, _}
    end

    test "a key removed behind the page's back triggers no balance lookup on the next save", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ai_path(org))
      assert render_async(lv) =~ "Connected"
      assert_received {:openrouter_called, "/api/v1/key"}

      {:ok, _} = org |> Repo.reload!() |> Organizations.clear_ai_key()

      html = save_form(lv, %{"openrouter_model" => "acme/model-y"})
      assert html =~ "AI settings saved"
      render_async(lv)

      assert Repo.reload!(org).openrouter_model == "acme/model-y"
      refute_received {:openrouter_called, _}
      refute render(lv) =~ "Connected"
    end

    test "cancelling keeps the key", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ai_path(org))
      lv |> element("#remove-ai-key") |> render_click()

      lv
      |> element("#remove-ai-key-modal button[phx-click=cancel_remove_ai_key]")
      |> render_click()

      refute has_element?(lv, "#remove-ai-key-modal")
      assert has_element?(lv, "#remove-ai-key")
      assert Organizations.get_decrypted_api_key(Repo.reload!(org)) == @plaintext
    end

    test "an admin demoted while the page is open cannot remove the key", %{org: org} do
      admin = user_fixture()
      membership = membership_fixture(admin, org, "admin")
      {:ok, lv, _} = live(log_in_user(build_conn(), admin), ai_path(org))

      set_role_silently(membership, "member")

      # The live access check drops the event before the handler (and its own
      # `require_admin`) runs: the page reloads instead of flashing "Not authorized".
      render_click(lv, "remove_ai_key", %{})
      {_path, flash} = assert_redirect(lv)
      assert flash["info"] == "Your access has changed — the page was reloaded."

      assert Organizations.get_decrypted_api_key(Repo.reload!(org)) == @plaintext
    end
  end

  describe "non-admin" do
    test "a member is redirected to the general settings page with an error", %{org: org} do
      member = user_fixture()
      membership_fixture(member, org, "member")
      conn = log_in_user(build_conn(), member)

      assert {:error, {:live_redirect, %{to: to, flash: %{"error" => "Not authorized"}}}} =
               live(conn, ai_path(org))

      assert to == ~p"/org/#{org.id}/settings"
    end
  end
end
