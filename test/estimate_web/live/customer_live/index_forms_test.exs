defmodule EstimateWeb.CustomerLive.IndexFormsTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}

  alias Estimate.{CRM, Portfolio, Repo}
  alias Estimate.CRM.Customer
  alias Estimate.Organizations.Currencies

  defp customers_path(org), do: ~p"/org/#{org.id}/customers"

  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    _ = membership_fixture(member, org, "member")

    %{
      org: org,
      owner: owner,
      member: member,
      usd: Currencies.get_currency_by_code(org.id, "USD")
    }
  end

  defp mount_as(conn, user, path) do
    {:ok, lv, _html} = live(log_in_user(conn, user), path)
    lv
  end

  defp customer_names(org), do: org.id |> CRM.list_customers() |> Enum.map(& &1.name)

  describe "create" do
    setup :setup_org

    test "admin creates a customer: key uppercased, country and currency kept", ctx do
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

      lv
      |> form("#customer-form", %{
        "customer" => %{
          "key" => "acme",
          "name" => "Acme Corp",
          "country" => "US",
          "website_url" => "https://acme.example",
          "default_currency_id" => ctx.usd.id,
          "description" => "Anvils"
        }
      })
      |> render_submit()

      assert_patch(lv, customers_path(ctx.org))

      customer = Repo.get_by!(Customer, name: "Acme Corp")
      assert customer.organization_id == ctx.org.id
      assert customer.key == "ACME"
      assert customer.country == "US"
      assert customer.default_currency_id == ctx.usd.id
      assert has_element?(lv, "#customer-#{customer.id}", "Acme Corp")
      assert render(lv) =~ "Customer created successfully"
      refute has_element?(lv, "#customer-form")
    end

    test "the add button patches to the new-customer modal", ctx do
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org))

      lv |> element("#add-customer") |> render_click()
      assert_patch(lv, customers_path(ctx.org) <> "/new")
      assert has_element?(lv, "#customer-form")
    end

    test "validate re-renders the form with the typed values", ctx do
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

      lv
      |> form("#customer-form", %{"customer" => %{"key" => "zz", "name" => "Typed name"}})
      |> render_change()

      assert has_element?(lv, "#customer-form input[name='customer[name]'][value='Typed name']")
      assert has_element?(lv, "#customer-form input[name='customer[key]'][value=ZZ]")
    end

    for {label, attrs} <- [
          {"a one-letter key", %{"key" => "A", "name" => "Short key"}},
          {"a country that is not a 2-letter ISO code",
           %{"key" => "CCODE", "name" => "Bad country", "country" => "USA"}},
          {"a website without an http(s) scheme",
           %{"key" => "WEBS", "name" => "Bad site", "website_url" => "ftp://acme.example"}},
          {"a blank name", %{"key" => "BLANK", "name" => ""}}
        ] do
      test "#{label} is refused: nothing stored, modal stays open", ctx do
        lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

        lv
        |> form("#customer-form", %{"customer" => unquote(Macro.escape(attrs))})
        |> render_submit()

        assert has_element?(lv, "#customer-form")
        assert customer_names(ctx.org) == []
      end
    end

    test "a duplicate key in the same organization is refused", ctx do
      customer_fixture(ctx.org, %{"key" => "DUPE", "name" => "First"})
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

      lv
      |> form("#customer-form", %{"customer" => %{"key" => "dupe", "name" => "Second"}})
      |> render_submit()

      assert has_element?(lv, "#customer-form")
      assert customer_names(ctx.org) == ["First"]
    end

    test "the same key is fine in another organization", ctx do
      %{organization: other} = user_with_organization_fixture()
      customer_fixture(other, %{"key" => "SAME", "name" => "Elsewhere"})
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

      lv
      |> form("#customer-form", %{"customer" => %{"key" => "same", "name" => "Here"}})
      |> render_submit()

      assert customer_names(ctx.org) == ["Here"]
    end

    test "a default currency of another organization is refused", ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign_usd = Currencies.get_currency_by_code(other.id, "USD")
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")

      html =
        render_submit(lv, "save", %{
          "customer" => %{
            "key" => "XORG",
            "name" => "Cross",
            "default_currency_id" => foreign_usd.id
          }
        })

      assert html =~ ~s(id="customer-form")
      assert customer_names(ctx.org) == []
    end
  end

  describe "edit" do
    setup :setup_org

    test "admin edits name and description; the row updates", ctx do
      customer = customer_fixture(ctx.org, %{"key" => "EDIT", "name" => "Before"})
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org))

      lv |> element("#edit-customer-#{customer.id}") |> render_click()
      assert_patch(lv, customers_path(ctx.org) <> "/#{customer.id}/edit")
      assert has_element?(lv, "#customer-form input[name='customer[name]'][value=Before]")

      lv
      |> form("#customer-form", %{"customer" => %{"name" => "After", "description" => "Renamed"}})
      |> render_submit()

      assert_patch(lv, customers_path(ctx.org))
      assert CRM.get_customer!(customer.id, ctx.org.id).name == "After"
      assert has_element?(lv, "#customer-#{customer.id}", "Renamed")
      assert render(lv) =~ "Customer updated successfully"
    end

    test "an invalid edit is refused and the stored customer is unchanged", ctx do
      customer = customer_fixture(ctx.org, %{"key" => "KEEP", "name" => "Stable"})
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/#{customer.id}/edit")

      lv |> form("#customer-form", %{"customer" => %{"country" => "USA"}}) |> render_submit()

      assert has_element?(lv, "#customer-form")
      assert CRM.get_customer!(customer.id, ctx.org.id).country == nil
    end

    test "another organization's customer id answers 'Customer not found'; customer untouched",
         ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = customer_fixture(other, %{"name" => "Foreign"})

      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(
                 log_in_user(ctx.conn, ctx.owner),
                 customers_path(ctx.org) <> "/#{foreign.id}/edit"
               )

      assert to == customers_path(ctx.org)
      assert flash["error"] == "Customer not found"
      assert Repo.without_rls(fn -> Repo.get!(Customer, foreign.id) end).name == "Foreign"
    end

    test "an unknown or malformed customer id in the edit URL answers 'Customer not found'",
         ctx do
      for id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
                 live(log_in_user(ctx.conn, ctx.owner), customers_path(ctx.org) <> "/#{id}/edit")

        assert to == customers_path(ctx.org)
        assert flash["error"] == "Customer not found"
      end
    end
  end

  describe "member (non-admin)" do
    setup :setup_org

    test "no add button; the save event is refused with 'Not authorized' (create)", ctx do
      lv = mount_as(ctx.conn, ctx.member, customers_path(ctx.org))
      refute has_element?(lv, "#add-customer")

      html =
        render_submit(lv, "save", %{"customer" => %{"key" => "MEM", "name" => "Member made"}})

      assert html =~ "Not authorized"
      assert customer_names(ctx.org) == []
    end

    test "opening the new-customer URL redirects to the list with Not authorized, no modal",
         ctx do
      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(log_in_user(ctx.conn, ctx.member), customers_path(ctx.org) <> "/new")

      assert to == customers_path(ctx.org)
      assert flash["error"] == "Not authorized"

      lv = mount_as(ctx.conn, ctx.member, customers_path(ctx.org))
      refute has_element?(lv, "#customer-form")
      assert customer_names(ctx.org) == []
    end

    test "an admin still gets the new-customer modal", ctx do
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org) <> "/new")
      assert has_element?(lv, "#customer-form")
    end

    test "opening the edit URL redirects to the list with Not authorized, no modal", ctx do
      customer = customer_fixture(ctx.org, %{"name" => "Admin only"})
      path = customers_path(ctx.org) <> "/#{customer.id}/edit"

      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(log_in_user(ctx.conn, ctx.member), path)

      assert to == customers_path(ctx.org)
      assert flash["error"] == "Not authorized"

      lv = mount_as(ctx.conn, ctx.member, customers_path(ctx.org))
      refute has_element?(lv, "#customer-form")
      assert CRM.get_customer!(customer.id, ctx.org.id).name == "Admin only"
    end

    test "a forged save from the list is refused", ctx do
      customer = customer_fixture(ctx.org, %{"name" => "Admin only"})
      lv = mount_as(ctx.conn, ctx.member, customers_path(ctx.org))

      assert render_submit(lv, "save", %{"customer" => %{"name" => "Member rename"}}) =~
               "Not authorized"

      assert CRM.get_customer!(customer.id, ctx.org.id).name == "Admin only"
    end
  end

  describe "watchtower filter (customers missing a description)" do
    setup :setup_org

    test "admin: ?watchtower=missing_description lists only undescribed customers", ctx do
      bare = customer_fixture(ctx.org, %{"name" => "Bare"})
      described = customer_fixture(ctx.org, %{"name" => "Described", "description" => "Has one"})

      lv =
        mount_as(
          ctx.conn,
          ctx.owner,
          customers_path(ctx.org) <> "?watchtower=missing_description"
        )

      assert has_element?(lv, "#customer-#{bare.id}")
      refute has_element?(lv, "#customer-#{described.id}")
      assert has_element?(lv, "span", "Showing: customers missing description")
    end

    test "the banner's close link returns to the full list", ctx do
      bare = customer_fixture(ctx.org, %{"name" => "Bare"})
      described = customer_fixture(ctx.org, %{"name" => "Described", "description" => "Has one"})

      lv =
        mount_as(
          ctx.conn,
          ctx.owner,
          customers_path(ctx.org) <> "?watchtower=missing_description"
        )

      lv |> element("#clear-watchtower-filter") |> render_click()

      assert has_element?(lv, "#customer-#{bare.id}")
      assert has_element?(lv, "#customer-#{described.id}")
      refute has_element?(lv, "span", "Showing: customers missing description")
    end

    test "member: the filter parameter is ignored (full list, no banner)", ctx do
      bare = customer_fixture(ctx.org, %{"name" => "Bare"})
      described = customer_fixture(ctx.org, %{"name" => "Described", "description" => "Has one"})

      lv =
        mount_as(
          ctx.conn,
          ctx.member,
          customers_path(ctx.org) <> "?watchtower=missing_description"
        )

      assert has_element?(lv, "#customer-#{bare.id}")
      assert has_element?(lv, "#customer-#{described.id}")
      refute has_element?(lv, "span", "Showing: customers missing description")
    end
  end

  describe "project-count pill is scoped to what the viewer can see" do
    setup :setup_org

    test "admin counts all projects; a collaborator only theirs; a non-collaborator none",
         ctx do
      customer = customer_fixture(ctx.org, %{"name" => "Shared"})
      shared = project_fixture(customer, ctx.owner)
      _private = project_fixture(customer, ctx.owner)
      {:ok, _} = Portfolio.add_collaborator(shared.id, ctx.member.id, "viewer")

      outsider = user_fixture()
      _ = membership_fixture(outsider, ctx.org, "member")

      pill = "#customer-#{customer.id}-count"

      admin_lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org))
      assert has_element?(admin_lv, pill, "2 projects")

      member_lv = mount_as(ctx.conn, ctx.member, customers_path(ctx.org))
      assert has_element?(member_lv, pill, "1 project")

      outsider_lv = mount_as(ctx.conn, outsider, customers_path(ctx.org))
      assert has_element?(outsider_lv, pill, "0 projects")
    end

    test "customers of another organization are not listed", ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = customer_fixture(other, %{"name" => "Foreign"})
      mine = customer_fixture(ctx.org, %{"name" => "Mine"})

      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org))

      assert has_element?(lv, "#customer-#{mine.id}")
      refute has_element?(lv, "#customer-#{foreign.id}")
    end
  end

  describe "empty state" do
    setup :setup_org

    test "no customers: the empty state is shown", ctx do
      lv = mount_as(ctx.conn, ctx.owner, customers_path(ctx.org))
      assert has_element?(lv, "p", "No customers yet")
    end
  end
end
