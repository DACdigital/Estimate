defmodule EstimateWeb.FormFieldErrorsTest do
  # The project and customer forms show a validation error next to EVERY field that
  # can fail (the error element id is "<form field id>-errors"), instead of
  # silently re-rendering; and what a user types in lower case (project key,
  # customer key/country) is accepted and stored upper-case.
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}

  alias Estimate.{CRM, Repo}
  alias Estimate.CRM.Customer
  alias Estimate.Portfolio.Project

  setup %{conn: conn} do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org, %{"key" => "CUS", "name" => "Cust"})
    %{conn: log_in_user(conn, owner), owner: owner, org: org, customer: customer}
  end

  defp projects_new(org), do: ~p"/org/#{org.id}/projects/new"
  defp customers_new(org), do: ~p"/org/#{org.id}/customers/new"

  defp error_text(lv, id),
    do:
      lv
      |> element("##{id}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.trim()

  describe "project form (index modal)" do
    test "a lower-case key creates the project with the upper-case key", ctx do
      {:ok, lv, _} = live(ctx.conn, projects_new(ctx.org))

      lv
      |> form("#project-form", %{
        "project" => %{"customer_id" => ctx.customer.id, "name" => "Lower", "key" => "web"}
      })
      |> render_submit()

      assert Repo.get_by!(Project, name: "Lower").key == "WEB"
    end

    test "an invalid key shows its error by the field and creates nothing", ctx do
      {:ok, lv, _} = live(ctx.conn, projects_new(ctx.org))

      html =
        lv
        |> form("#project-form", %{
          "project" => %{"customer_id" => ctx.customer.id, "name" => "Bad key", "key" => "w-eb"}
        })
        |> render_submit()

      assert has_element?(lv, "#project_key-errors")
      assert error_text(lv, "project_key-errors") =~ "must be uppercase letters and numbers only"
      refute html =~ "Project created"
      refute has_element?(lv, "#project_name-errors")
      assert Repo.all(Project) == []
    end

    test "every field that can fail shows its error", ctx do
      {:ok, lv, _} = live(ctx.conn, projects_new(ctx.org))

      # forged values the browser controls would not offer, plus real invalid input
      render_submit(lv, "save", %{
        "project" => %{
          "customer_id" => ctx.customer.id,
          "name" => "",
          "key" => "A",
          "repository_url" => "ftp://x",
          "currency_id" => Ecto.UUID.generate()
        }
      })

      for field <- ~w(name key repository_url currency_id) do
        assert has_element?(lv, "#project_#{field}-errors"), "no error element for #{field}"
      end

      refute has_element?(lv, "#project_short_description-errors")
      assert Repo.all(Project) == []
    end

    test "errors appear only for fields the user has touched while typing", ctx do
      {:ok, lv, _} = live(ctx.conn, projects_new(ctx.org))

      lv
      |> form("#project-form", %{"project" => %{"key" => "w-eb"}})
      |> render_change(%{"_target" => ["project", "key"], "project" => %{"_unused_name" => ""}})

      assert has_element?(lv, "#project_key-errors")
      refute has_element?(lv, "#project_name-errors")
    end
  end

  describe "project form (details card on the project page)" do
    test "a lower-case key is saved upper-case; an invalid one shows its error", ctx do
      project = project_fixture(ctx.customer, ctx.owner, %{"name" => "Details", "key" => "OLD"})
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}/projects/#{project.id}")

      lv |> form("#project-form", %{"project" => %{"key" => "w-eb"}}) |> render_submit()
      assert has_element?(lv, "#project_key-errors")
      assert Repo.get!(Project, project.id).key == "OLD"

      lv |> form("#project-form", %{"project" => %{"key" => "new"}}) |> render_submit()
      refute has_element?(lv, "#project_key-errors")
      assert Repo.get!(Project, project.id).key == "NEW"
    end

    test "a status and a currency the browser would not offer show their errors", ctx do
      project = project_fixture(ctx.customer, ctx.owner, %{"name" => "Details"})
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}/projects/#{project.id}")

      render_submit(lv, "save", %{
        "project" => %{"status" => "bogus", "currency_id" => Ecto.UUID.generate()}
      })

      assert has_element?(lv, "#project_status-errors")
      assert has_element?(lv, "#project_currency_id-errors")
      assert Repo.get!(Project, project.id).status == "active"
    end

    test "an empty name and a bad repository URL show their errors", ctx do
      project = project_fixture(ctx.customer, ctx.owner, %{"name" => "Details"})
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}/projects/#{project.id}")

      lv
      |> form("#project-form", %{"project" => %{"name" => "", "repository_url" => "ftp://x"}})
      |> render_submit()

      assert has_element?(lv, "#project_name-errors")
      assert has_element?(lv, "#project_repository_url-errors")
      assert Repo.get!(Project, project.id).name == "Details"
    end
  end

  describe "customer form" do
    test "a lower-case country and key are stored upper-case", ctx do
      {:ok, lv, _} = live(ctx.conn, customers_new(ctx.org))

      lv
      |> form("#customer-form", %{
        "customer" => %{"key" => "lowr", "name" => "Lower Inc", "country" => "us"}
      })
      |> render_submit()

      customer = Repo.get_by!(Customer, name: "Lower Inc")
      assert {customer.key, customer.country} == {"LOWR", "US"}
    end

    test "an invalid country shows its error by the field and creates nothing", ctx do
      {:ok, lv, _} = live(ctx.conn, customers_new(ctx.org))

      lv
      |> form("#customer-form", %{
        "customer" => %{"key" => "BADC", "name" => "Bad country", "country" => "USA"}
      })
      |> render_submit()

      assert error_text(lv, "customer_country-errors") =~ "must be 2-letter ISO code"
      refute has_element?(lv, "#customer_key-errors")
      assert CRM.list_customers(ctx.org.id) |> Enum.map(& &1.name) == ["Cust"]
    end

    test "every field that can fail shows its error", ctx do
      {:ok, lv, _} = live(ctx.conn, customers_new(ctx.org))

      render_submit(lv, "save", %{
        "customer" => %{
          "key" => "A",
          "name" => "",
          "country" => "USA",
          "website_url" => "ftp://x",
          "default_currency_id" => Ecto.UUID.generate()
        }
      })

      for field <- ~w(key name country website_url default_currency_id) do
        assert has_element?(lv, "#customer_#{field}-errors"), "no error element for #{field}"
      end

      refute has_element?(lv, "#customer_description-errors")
      assert CRM.list_customers(ctx.org.id) |> Enum.map(& &1.name) == ["Cust"]
    end
  end
end
