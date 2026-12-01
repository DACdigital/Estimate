defmodule EstimateWeb.CustomerLive.ShowTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{CRM, Portfolio, Repo}
  alias Estimate.CRM.Customer
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio.Project

  defp show_path(org, customer), do: ~p"/org/#{org.id}/customers/#{customer.id}"

  defp setup_customer(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    _ = membership_fixture(member, org, "member")
    usd = Currencies.get_currency_by_code(org.id, "USD")

    customer =
      customer_fixture(org, %{
        "key" => "SHOW",
        "name" => "Showcase Ltd",
        "country" => "DE",
        "website_url" => "https://showcase.example",
        "description" => "Makes shows",
        "default_currency_id" => usd.id
      })

    %{org: org, owner: owner, member: member, customer: customer}
  end

  defp mount_as(conn, user, org, customer) do
    {:ok, lv, _html} = live(log_in_user(conn, user), show_path(org, customer))
    lv
  end

  describe "header and projects" do
    setup :setup_customer

    test "shows name, key, country, description, website and default currency", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)

      assert has_element?(lv, "h1", "Showcase Ltd")
      assert has_element?(lv, "span.font-mono", "SHOW")
      assert has_element?(lv, "span", "DE")
      assert has_element?(lv, "p", "Makes shows")
      assert has_element?(lv, ~s{a[href="https://showcase.example"]})
      assert has_element?(lv, "span", "Default: USD")
    end

    test "a customer without projects shows the empty state", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)
      assert has_element?(lv, "p", "No projects yet")
    end

    test "admin sees every project of the customer, with status and description", ctx do
      p1 =
        project_fixture(ctx.customer, ctx.owner, %{
          "name" => "Alpha",
          "short_description" => "First"
        })

      p2 = project_fixture(ctx.customer, ctx.owner, %{"name" => "Beta"})

      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)

      assert has_element?(lv, "#customer-project-#{p1.id}", "Alpha")
      assert has_element?(lv, "#customer-project-#{p1.id}", "First")
      assert has_element?(lv, "#customer-project-#{p1.id}", "active")
      assert has_element?(lv, "#customer-project-#{p2.id}", "Beta")
    end

    test "a member sees only the projects they collaborate on", ctx do
      mine = project_fixture(ctx.customer, ctx.owner, %{"name" => "Mine"})
      hidden = project_fixture(ctx.customer, ctx.owner, %{"name" => "Hidden"})
      {:ok, _} = Portfolio.add_collaborator(mine.id, ctx.member.id, "viewer")

      lv = mount_as(ctx.conn, ctx.member, ctx.org, ctx.customer)

      assert has_element?(lv, "#customer-project-#{mine.id}")
      refute has_element?(lv, "#customer-project-#{hidden.id}")
    end

    test "a member without any collaboration sees the empty state", ctx do
      project_fixture(ctx.customer, ctx.owner, %{"name" => "Hidden"})

      lv = mount_as(ctx.conn, ctx.member, ctx.org, ctx.customer)

      assert has_element?(lv, "p", "No projects yet")
    end

    test "the new-project link carries the customer id", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)

      assert has_element?(
               lv,
               ~s{a[href="/org/#{ctx.org.id}/projects/new?customer_id=#{ctx.customer.id}"]}
             )
    end

    test "a customer of another organization answers 'Customer not found'", ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = customer_fixture(other, %{"name" => "Foreign"})

      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(log_in_user(ctx.conn, ctx.owner), show_path(ctx.org, foreign))

      assert to == ~p"/org/#{ctx.org.id}/customers"
      assert flash["error"] == "Customer not found"
    end

    test "an unknown or malformed customer id answers 'Customer not found'", ctx do
      for id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
                 live(log_in_user(ctx.conn, ctx.owner), ~p"/org/#{ctx.org.id}/customers/#{id}")

        assert to == ~p"/org/#{ctx.org.id}/customers"
        assert flash["error"] == "Customer not found"
      end
    end

    test "only admins get the delete button", ctx do
      assert has_element?(
               mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer),
               "#delete-customer"
             )

      refute has_element?(
               mount_as(ctx.conn, ctx.member, ctx.org, ctx.customer),
               "#delete-customer"
             )
    end
  end

  describe "delete" do
    setup :setup_customer

    test "the confirmation lists what will be deleted", ctx do
      project = project_fixture(ctx.customer, ctx.owner)
      estimation_fixture(project)
      estimation_fixture(project)
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)

      lv |> element("#delete-customer") |> render_click()

      assert has_element?(lv, "#delete-customer-modal li", "1 projects")
      assert has_element?(lv, "#delete-customer-modal li", "2 estimations")
    end

    test "the confirm button stays disabled until the exact name is typed", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)
      lv |> element("#delete-customer") |> render_click()

      assert has_element?(lv, "#confirm-delete-customer[disabled]")

      lv |> element("#delete-confirmation-input") |> render_keyup(%{"value" => "Showcase"})
      assert has_element?(lv, "#confirm-delete-customer[disabled]")

      lv |> element("#delete-confirmation-input") |> render_keyup(%{"value" => "Showcase Ltd"})
      refute has_element?(lv, "#confirm-delete-customer[disabled]")
    end

    test "a forged delete with a wrong confirmation flashes 'Name does not match'", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)
      lv |> element("#delete-customer") |> render_click()
      render_hook(lv, "validate_delete_confirmation", %{"value" => "nope"})

      assert render_hook(lv, "delete", %{}) =~ "Name does not match"
      assert CRM.get_customer!(ctx.customer.id, ctx.org.id)
    end

    test "cancel closes the modal and clears the typed name", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)
      lv |> element("#delete-customer") |> render_click()
      lv |> element("#delete-confirmation-input") |> render_keyup(%{"value" => "Showcase Ltd"})

      lv |> element("#delete-customer-modal button[phx-click=cancel_delete]") |> render_click()
      refute has_element?(lv, "#delete-customer-modal")

      lv |> element("#delete-customer") |> render_click()
      assert has_element?(lv, "#confirm-delete-customer[disabled]")
    end

    test "confirmed delete removes the customer together with its projects", ctx do
      project = project_fixture(ctx.customer, ctx.owner)
      lv = mount_as(ctx.conn, ctx.owner, ctx.org, ctx.customer)
      lv |> element("#delete-customer") |> render_click()
      lv |> element("#delete-confirmation-input") |> render_keyup(%{"value" => "Showcase Ltd"})

      lv |> element("#confirm-delete-customer") |> render_click()

      assert_redirect(lv, ~p"/org/#{ctx.org.id}/customers")
      assert Repo.get(Customer, ctx.customer.id) == nil
      assert Repo.get(Project, project.id) == nil
    end

    test "a member's forged confirm_delete / delete are refused and delete nothing", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org, ctx.customer)

      assert render_hook(lv, "confirm_delete", %{}) =~ "Not authorized"
      refute has_element?(lv, "#delete-customer-modal")

      render_hook(lv, "validate_delete_confirmation", %{"value" => "Showcase Ltd"})
      assert render_hook(lv, "delete", %{}) =~ "Not authorized"
      assert CRM.get_customer!(ctx.customer.id, ctx.org.id)
    end
  end
end
