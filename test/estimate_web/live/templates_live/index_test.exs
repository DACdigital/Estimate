defmodule EstimateWeb.TemplatesLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, TemplatesFixtures}

  alias Estimate.EstimationEngine.JsonImport
  alias Estimate.{Repo, Templates}
  alias Estimate.Templates.EstimationTemplate

  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    _ = membership_fixture(member, org, "member")
    %{org: org, owner: owner, member: member}
  end

  defp index_path(org), do: ~p"/org/#{org.id}/templates"

  defp mount_as(conn, user, org) do
    {:ok, lv, _html} = live(log_in_user(conn, user), index_path(org))
    lv
  end

  defp names(org), do: org.id |> Templates.list_estimation_templates() |> Enum.map(& &1.name)

  defp import_json do
    Jason.encode!(%{
      "estimation" => "Imported plan",
      "description" => "From JSON",
      "epics" => [
        %{"name" => "Epic A", "tasks" => [%{"name" => "T1"}, %{"name" => "T2"}]},
        %{"name" => "Epic B", "tasks" => [%{"name" => "T3"}]}
      ]
    })
  end

  defp json_mode(lv) do
    lv |> element("#creation-mode-json") |> render_click()
  end

  defp change_import(lv, json, name \\ "") do
    lv
    |> form("#import-template-form", %{"json_input" => json, "template_name" => name})
    |> render_change()
  end

  describe "list" do
    setup :setup_org

    test "cards show name, description, epic and task counts and link to the show page", ctx do
      template = template_fixture(ctx.org, %{name: "Web shop", description: "Shop skeleton"})

      {:ok, _} =
        Templates.create_template_epic(%{
          "name" => "Checkout",
          "position" => 0,
          "estimation_template_id" => template.id
        })

      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      assert has_element?(lv, "#template-link-#{template.id}", "Web shop")
      assert has_element?(lv, "#template-link-#{template.id}", "Shop skeleton")
      assert has_element?(lv, "#template-link-#{template.id}", "1 epics")
      assert has_element?(lv, "#template-link-#{template.id}", "0 tasks")

      lv |> element("#template-link-#{template.id}") |> render_click()
      assert_redirect(lv, ~p"/org/#{ctx.org.id}/templates/#{template.id}")
    end

    test "empty state when the organization has no templates", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      assert has_element?(lv, "p", "No templates yet")
    end

    test "another organization's template is not listed", ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = template_fixture(other, %{name: "Foreign tpl"})
      mine = template_fixture(ctx.org, %{name: "Mine tpl"})

      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      assert has_element?(lv, "#template-link-#{mine.id}")
      refute has_element?(lv, "#template-link-#{foreign.id}")
    end

    test "member sees the list but no create forms and no delete buttons", ctx do
      template = template_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.member, ctx.org)

      assert has_element?(lv, "#template-link-#{template.id}")
      refute has_element?(lv, "#create-template-form")
      refute has_element?(lv, "#creation-mode-json")
      refute has_element?(lv, "#delete-template-#{template.id}")
    end
  end

  describe "create from scratch" do
    setup :setup_org

    test "creates the template and navigates to its show page", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      lv |> form("#create-template-form", %{"name" => "Fresh template"}) |> render_submit()

      template = Repo.get_by!(EstimationTemplate, name: "Fresh template")
      assert template.organization_id == ctx.org.id
      assert_redirect(lv, ~p"/org/#{ctx.org.id}/templates/#{template.id}")
    end

    test "an empty name is ignored: nothing created, no navigation", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      render_hook(lv, "create_template", %{"name" => ""})

      assert names(ctx.org) == []
      assert has_element?(lv, "p", "No templates yet")
    end

    test "an over-long name is refused with a flash", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      html = render_hook(lv, "create_template", %{"name" => String.duplicate("x", 500)})

      assert html =~ "Could not create template"
      assert names(ctx.org) == []
    end
  end

  describe "delete" do
    setup :setup_org

    test "confirm modal first; cancel keeps the template", ctx do
      template = template_fixture(ctx.org, %{name: "Keep me"})
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      lv |> element("#delete-template-#{template.id}") |> render_click()
      assert has_element?(lv, "#delete-template-modal", "Keep me")

      lv |> element("#delete-template-modal button[phx-click=cancel_delete]") |> render_click()
      refute has_element?(lv, "#delete-template-modal")
      assert names(ctx.org) == ["Keep me"]
    end

    test "confirming deletes the template and removes its card", ctx do
      template = template_fixture(ctx.org, %{name: "Drop me"})
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      lv |> element("#delete-template-#{template.id}") |> render_click()

      html =
        lv
        |> element("#delete-template-modal button[phx-click=delete_template]")
        |> render_click()

      assert html =~ "Template deleted"
      refute has_element?(lv, "#template-link-#{template.id}")
      assert names(ctx.org) == []
    end
  end

  describe "import from JSON" do
    setup :setup_org

    test "switching the mode shows the import form and back", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      json_mode(lv)
      assert has_element?(lv, "#import-template-form")
      refute has_element?(lv, "#create-template-form")

      lv |> element("#creation-mode-manual") |> render_click()
      assert has_element?(lv, "#create-template-form")
      refute has_element?(lv, "#import-template-form")
    end

    test "valid JSON shows the counts and auto-fills the template name", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      change_import(lv, import_json())

      assert has_element?(lv, "#import-template-form p", "2 epics, 3 tasks will be imported")

      assert has_element?(
               lv,
               "#import-template-form input[name=template_name][value='Imported plan']"
             )
    end

    test "an explicit template name is not overwritten by the JSON's name", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      change_import(lv, import_json(), "My name")

      assert has_element?(lv, "#import-template-form input[name=template_name][value='My name']")
    end

    test "invalid JSON shows the error and keeps the submit button disabled", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      change_import(lv, "{nope")

      assert has_element?(lv, "#import-template-form p.text-error", "Invalid JSON")
      assert has_element?(lv, "#import-template-form button[type=submit][disabled]")
    end

    test "clearing the textarea clears the parse result", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      change_import(lv, import_json())
      assert has_element?(lv, "#import-template-form", "will be imported")

      change_import(lv, "")

      refute has_element?(lv, "#import-template-form", "will be imported")
      assert has_element?(lv, "#import-template-form button[type=submit][disabled]")
    end

    test "a change event without json_input only tracks the template name", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      render_hook(lv, "validate_template_json", %{"template_name" => "Typed name"})

      assert has_element?(
               lv,
               "#import-template-form input[name=template_name][value='Typed name']"
             )
    end

    test "submitting creates the template with its epics and tasks and navigates", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)
      change_import(lv, import_json())

      lv |> form("#import-template-form") |> render_submit()

      [template] = Templates.list_estimation_templates(ctx.org.id)
      assert template.name == "Imported plan"
      assert template.description == "From JSON"
      assert template.epics |> Enum.map(& &1.name) |> Enum.sort() == ["Epic A", "Epic B"]
      assert template.epics |> Enum.flat_map(& &1.tasks) |> length() == 3
      assert_redirect(lv, ~p"/org/#{ctx.org.id}/templates/#{template.id}")
    end

    test "submitting without a parsed document flashes and creates nothing", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      html = render_hook(lv, "create_template_from_json", %{"template_name" => "Nothing"})

      assert html =~ "No valid JSON to import"
      assert names(ctx.org) == []
    end

    test "an over-long name makes the import fail with a flash", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)
      change_import(lv, import_json())

      html =
        render_hook(lv, "create_template_from_json", %{
          "template_name" => String.duplicate("x", 500)
        })

      assert html =~ "Could not import template"
      assert names(ctx.org) == []
    end

    test "a file upload event parses the content and fills the name", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      render_hook(lv, "json_file_uploaded", %{"content" => import_json()})

      assert has_element?(lv, "#import-template-form p", "2 epics, 3 tasks will be imported")

      assert has_element?(
               lv,
               "#import-template-form input[name=template_name][value='Imported plan']"
             )

      render_hook(lv, "json_file_uploaded", %{"content" => "garbage"})
      assert has_element?(lv, "#import-template-form p.text-error", "Invalid JSON")
    end

    test "download_json_schema pushes a file download; copy_agent_prompt pushes the prompt",
         ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      json_mode(lv)

      render_hook(lv, "download_json_schema", %{})
      assert_push_event(lv, "download_file", %{filename: "estimation-schema.json"})

      html = render_hook(lv, "copy_agent_prompt", %{})
      assert_push_event(lv, "copy_to_clipboard", %{text: text})
      assert text == JsonImport.agent_prompt()
      assert html =~ "Agent prompt copied"
    end
  end

  describe "member forged events (require_admin)" do
    setup :setup_org

    test "create_template", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)

      assert render_hook(lv, "create_template", %{"name" => "Sneaky"}) =~ "Not authorized"
      assert names(ctx.org) == []
    end

    test "create_template_from_json", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)

      render_hook(lv, "json_file_uploaded", %{"content" => import_json()})

      assert render_hook(lv, "create_template_from_json", %{"template_name" => "Sneaky"}) =~
               "Not authorized"

      assert names(ctx.org) == []
    end

    test "confirm_delete opens no modal, and delete_template deletes nothing", ctx do
      template = template_fixture(ctx.org, %{name: "Protected"})
      lv = mount_as(ctx.conn, ctx.member, ctx.org)

      assert render_hook(lv, "confirm_delete", %{"id" => template.id}) =~ "Not authorized"
      refute has_element?(lv, "#delete-template-modal")

      assert render_hook(lv, "delete_template", %{}) =~ "Not authorized"
      assert names(ctx.org) == ["Protected"]
    end

    test "an admin's confirm_delete still opens the modal", ctx do
      template = template_fixture(ctx.org, %{name: "Deletable"})
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      render_hook(lv, "confirm_delete", %{"id" => template.id})
      assert has_element?(lv, "#delete-template-modal", "Deletable")
    end
  end

  describe "organization isolation" do
    setup :setup_org

    test "confirm_delete with another organization's template id answers 'Template not found'; nothing deleted",
         ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = template_fixture(other, %{name: "Foreign tpl"})
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      html = render_hook(lv, "confirm_delete", %{"id" => foreign.id})

      assert html =~ "Template not found"
      refute has_element?(lv, "#delete-template-modal")

      assert Repo.without_rls(fn -> Repo.get!(EstimationTemplate, foreign.id) end).name ==
               "Foreign tpl"
    end

    test "confirm_delete with an unknown or malformed id answers the same 'Template not found'",
         ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      for id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        assert render_hook(lv, "confirm_delete", %{"id" => id}) =~ "Template not found"
        refute has_element?(lv, "#delete-template-modal")
      end
    end
  end
end
