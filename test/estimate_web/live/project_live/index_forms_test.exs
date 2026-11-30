defmodule EstimateWeb.ProjectLive.IndexFormsTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}

  alias Estimate.{Accounts, Portfolio, Repo}
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio.Project

  defp projects_path(org), do: ~p"/org/#{org.id}/projects"

  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    _ = membership_fixture(member, org, "member")

    %{
      org: org,
      owner: owner,
      member: member,
      usd: Currencies.get_currency_by_code(org.id, "USD"),
      eur: Currencies.get_currency_by_code(org.id, "EUR")
    }
  end

  defp mount_as(conn, user, path) do
    {:ok, lv, _html} = live(log_in_user(conn, user), path)
    lv
  end

  defp project_names(org, user, role),
    do: org.id |> Portfolio.list_projects(user.id, role) |> Enum.map(& &1.name) |> Enum.sort()

  defp set_status(project, status) do
    {:ok, project} = Portfolio.update_project(project, %{"status" => status})
    project
  end

  describe "create" do
    setup :setup_org

    test "creates the project, copies the role templates, makes the creator an owner", ctx do
      customer = customer_fixture(ctx.org, %{"key" => "CUS", "name" => "Cust"})
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{
          "customer_id" => customer.id,
          "key" => "WEB",
          "currency_id" => ctx.usd.id,
          "name" => "New site",
          "short_description" => "One-liner",
          "repository_url" => "https://example.com/repo"
        }
      })
      |> render_submit()

      project = Repo.get_by!(Project, name: "New site")
      assert_redirect(lv, ~p"/org/#{ctx.org.id}/projects/#{project.id}")

      assert project.organization_id == ctx.org.id
      assert project.customer_id == customer.id
      assert project.key == "WEB"
      assert project.currency_id == ctx.usd.id

      collaborator = Portfolio.get_collaborator(project.id, ctx.owner.id)
      assert collaborator.role == "owner"

      templates = Accounts.list_role_templates(ctx.org.id)

      roles =
        Portfolio.get_project_with_roles!(project.id, ctx.org.id).roles
        |> Enum.sort_by(& &1.position)

      assert Enum.map(roles, & &1.abbreviation) == Enum.map(templates, & &1.abbreviation)

      ba_template = Enum.find(templates, &(&1.abbreviation == "BA"))
      ba_role = Enum.find(roles, &(&1.abbreviation == "BA"))
      [usd_rate] = ba_template.rates
      assert Decimal.equal?(ba_role.hourly_rate, usd_rate.hourly_rate)
      assert Decimal.equal?(ba_role.pm_overhead, ba_template.pm_overhead)
    end

    test "a currency without a template rate gives copied roles a zero rate", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{
          "customer_id" => customer.id,
          "currency_id" => ctx.eur.id,
          "name" => "EUR project"
        }
      })
      |> render_submit()

      project = Repo.get_by!(Project, name: "EUR project")
      roles = Portfolio.get_project_with_roles!(project.id, ctx.org.id).roles
      assert roles != []
      assert Enum.all?(roles, &Decimal.equal?(&1.hourly_rate, 0))
    end

    test "choosing a customer fills the key prefix and inherits its default currency", ctx do
      {:ok, customer} =
        Estimate.CRM.create_customer(ctx.org.id, %{
          "key" => "PRE",
          "name" => "Prefix Inc",
          "default_currency_id" => ctx.eur.id
        })

      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")
      assert has_element?(lv, "#project-form span", "---")

      lv
      |> element("#project-form select[name='project[customer_id]']")
      |> render_change(%{"project" => %{"customer_id" => customer.id}})

      assert has_element?(lv, "#project-form span.font-mono", "PRE")

      assert has_element?(
               lv,
               "#project-form select[name='project[currency_id]'] option[selected][value='#{ctx.eur.id}']"
             )
    end

    test "typing a key previews the full composite key", ctx do
      customer = customer_fixture(ctx.org, %{"key" => "PRE", "name" => "Prefix Inc"})
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> element("#project-form select[name='project[customer_id]']")
      |> render_change(%{"project" => %{"customer_id" => customer.id}})

      lv
      |> form("#project-form", %{"project" => %{"customer_id" => customer.id, "key" => "abc"}})
      |> render_change()

      assert has_element?(lv, "#project-form p span.font-mono", "PRE-ABC")
    end

    test "an inherited default currency is applied even when none is chosen", ctx do
      {:ok, customer} =
        Estimate.CRM.create_customer(ctx.org.id, %{
          "key" => "INH",
          "name" => "Inherits",
          "default_currency_id" => ctx.eur.id
        })

      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{"customer_id" => customer.id, "name" => "Inherited"}
      })
      |> render_submit()

      assert Repo.get_by!(Project, name: "Inherited").currency_id == ctx.eur.id
    end

    test "a blank name is refused: modal stays open, nothing created", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{"project" => %{"customer_id" => customer.id, "name" => ""}})
      |> render_submit()

      assert has_element?(lv, "#project-form")
      assert Repo.all(Project) == []
    end

    test "the New Project link of a customer page preselects that customer", ctx do
      other = customer_fixture(ctx.org, %{"key" => "OTH", "name" => "Other"})

      customer =
        customer_fixture(ctx.org, %{
          "key" => "PRE",
          "name" => "Prefilled",
          "default_currency_id" => ctx.eur.id
        })

      lv = mount_as(ctx.conn, ctx.owner, ~p"/org/#{ctx.org.id}/customers/#{customer.id}")

      assert {:ok, lv, _html} =
               lv
               |> element(
                 ~s(a[href="/org/#{ctx.org.id}/projects/new?customer_id=#{customer.id}"])
               )
               |> render_click()
               |> follow_redirect(ctx.conn |> log_in_user(ctx.owner))

      assert has_element?(
               lv,
               ~s(#project-form select[name="project[customer_id]"] option[selected][value="#{customer.id}"])
             )

      refute has_element?(
               lv,
               ~s(#project-form select[name="project[customer_id]"] option[selected][value="#{other.id}"])
             )

      # same state as picking the customer by hand: key prefix and inherited currency
      assert has_element?(lv, "#project-form", "PRE")

      assert has_element?(
               lv,
               ~s(#project-form select[name="project[currency_id]"] option[selected][value="#{ctx.eur.id}"])
             )

      # no error is shown on a form nobody touched yet
      refute has_element?(lv, "#project_customer_id-errors")

      lv |> form("#project-form", %{"project" => %{"name" => "Pre-picked"}}) |> render_submit()

      project = Repo.get_by!(Project, name: "Pre-picked")
      assert project.customer_id == customer.id
    end

    test "a customer id that is not a visible customer of this organization selects nothing",
         ctx do
      %{organization: other_org} = user_with_organization_fixture()
      foreign = customer_fixture(other_org, %{"key" => "FOR", "name" => "Foreign"})
      customer_fixture(ctx.org, %{"key" => "MIN", "name" => "Mine"})

      for id <- [foreign.id, "not-a-uuid", Ecto.UUID.generate(), ""] do
        lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new?customer_id=#{id}")

        assert has_element?(lv, "#project-form")

        refute has_element?(
                 lv,
                 "#project-form select[name='project[customer_id]'] option[selected]"
               )

        refute has_element?(lv, "#project-form", "FOR-")
      end
    end

    test "a one-letter key is refused", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{"customer_id" => customer.id, "name" => "Short key", "key" => "A"}
      })
      |> render_submit()

      assert has_element?(lv, "#project-form")
      assert Repo.all(Project) == []
    end

    test "a repository URL without a scheme is refused", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{
          "customer_id" => customer.id,
          "name" => "Bad repo",
          "repository_url" => "ftp://example.com/x"
        }
      })
      |> render_submit()

      assert has_element?(lv, "#project-form")
      assert Repo.all(Project) == []
    end

    test "a duplicate key under the same customer is refused", ctx do
      customer = customer_fixture(ctx.org)
      project_fixture(customer, ctx.owner, %{"key" => "DUP", "name" => "First"})
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{"customer_id" => customer.id, "name" => "Second", "key" => "DUP"}
      })
      |> render_submit()

      assert has_element?(lv, "#project-form")
      assert project_names(ctx.org, ctx.owner, "owner") == ["First"]
    end

    test "a customer of another organization is refused with a field error and creates nothing",
         ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign = customer_fixture(other)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      render_submit(lv, "save", %{
        "project" => %{"customer_id" => foreign.id, "name" => "Cross-org"}
      })

      assert has_element?(
               lv,
               "#project_customer_id-errors",
               "does not belong to this organization"
             )

      assert Repo.without_rls(fn -> Repo.all(Project) end) == []
    end

    test "a currency of another organization is refused", ctx do
      %{organization: other} = user_with_organization_fixture()
      foreign_usd = Currencies.get_currency_by_code(other.id, "USD")
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/new")

      render_submit(lv, "save", %{
        "project" => %{
          "customer_id" => customer.id,
          "name" => "Foreign cur",
          "currency_id" => foreign_usd.id
        }
      })

      assert has_element?(lv, "#project-form")
      assert Repo.all(Project) == []
    end

    test "a plain member can create a project and then sees it as its owner", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.member, projects_path(ctx.org) <> "/new")

      lv
      |> form("#project-form", %{
        "project" => %{"customer_id" => customer.id, "name" => "By member"}
      })
      |> render_submit()

      project = Repo.get_by!(Project, name: "By member")
      assert Portfolio.get_collaborator(project.id, ctx.member.id).role == "owner"
      assert project_names(ctx.org, ctx.member, "member") == ["By member"]
    end

    test "a forged save from the plain index (no form context) is refused", ctx do
      customer = customer_fixture(ctx.org)
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      html =
        render_submit(lv, "save", %{
          "project" => %{"customer_id" => customer.id, "name" => "Forged"}
        })

      assert html =~ "Not authorized"
      assert Repo.all(Project) == []
    end
  end

  describe "edit" do
    setup :setup_org

    test "admin edits the project: fields persist, status changes, redirect to show", ctx do
      customer = customer_fixture(ctx.org, %{"key" => "ED"})
      project = project_fixture(customer, ctx.owner, %{"name" => "Before", "key" => "OLD"})
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      lv |> element("#edit-project-#{project.id}") |> render_click()
      assert_patch(lv, projects_path(ctx.org) <> "/#{project.id}/edit")
      assert has_element?(lv, "#project-form input[name='project[name]'][value=Before]")
      assert has_element?(lv, "#project-form select[name='project[customer_id]'][disabled]")
      assert has_element?(lv, "#project-form select[name='project[status]']")

      lv
      |> form("#project-form", %{"project" => %{"name" => "After", "status" => "completed"}})
      |> render_submit()

      assert_redirect(lv, ~p"/org/#{ctx.org.id}/projects/#{project.id}")
      reloaded = Repo.get!(Project, project.id)
      assert {reloaded.name, reloaded.status} == {"After", "completed"}
    end

    test "an invalid edit keeps the stored project unchanged", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Stable"})
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org) <> "/#{project.id}/edit")

      lv |> form("#project-form", %{"project" => %{"name" => ""}}) |> render_submit()

      assert has_element?(lv, "#project-form")
      assert Repo.get!(Project, project.id).name == "Stable"
    end

    test "a member who does not collaborate is bounced from the edit URL", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Not yours"})
      index_path = projects_path(ctx.org)

      assert {:error, {:live_redirect, %{to: ^index_path, flash: %{"error" => "Not authorized"}}}} =
               live(log_in_user(ctx.conn, ctx.member), index_path <> "/#{project.id}/edit")
    end

    test "a project of another organization raises for an admin", ctx do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert_raise Ecto.NoResultsError, fn ->
        live(log_in_user(ctx.conn, ctx.owner), projects_path(ctx.org) <> "/#{foreign.id}/edit")
      end
    end
  end

  describe "filters" do
    setup :setup_org

    setup ctx do
      customer = customer_fixture(ctx.org)
      active = project_fixture(customer, ctx.owner, %{"name" => "Act"})

      done =
        customer |> project_fixture(ctx.owner, %{"name" => "Done"}) |> set_status("completed")

      old = customer |> project_fixture(ctx.owner, %{"name" => "Old"}) |> set_status("archived")
      %{active: active, done: done, old: old}
    end

    test "defaults to active projects only", ctx do
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      assert has_element?(lv, "#project-#{ctx.active.id}")
      refute has_element?(lv, "#project-#{ctx.done.id}")
      refute has_element?(lv, "#project-#{ctx.old.id}")
    end

    test "'All' shows every status and 'Active' narrows again", ctx do
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      lv |> element("#filter-all") |> render_click()
      assert has_element?(lv, "#project-#{ctx.active.id}")
      assert has_element?(lv, "#project-#{ctx.done.id}")
      assert has_element?(lv, "#project-#{ctx.old.id}")

      lv |> element("#filter-active") |> render_click()
      assert has_element?(lv, "#project-#{ctx.active.id}")
      refute has_element?(lv, "#project-#{ctx.done.id}")
    end

    test "a forged filter value for completed / archived narrows to that status", ctx do
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      render_hook(lv, "toggle_filter", %{"filter" => "completed"})
      assert has_element?(lv, "#project-#{ctx.done.id}")
      refute has_element?(lv, "#project-#{ctx.active.id}")

      render_hook(lv, "toggle_filter", %{"filter" => "archived"})
      assert has_element?(lv, "#project-#{ctx.old.id}")
      refute has_element?(lv, "#project-#{ctx.done.id}")
    end

    test "an unknown filter value falls back to all statuses", ctx do
      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      render_hook(lv, "toggle_filter", %{"filter" => "bogus"})

      assert has_element?(lv, "#project-#{ctx.active.id}")
      assert has_element?(lv, "#project-#{ctx.old.id}")
    end

    test "admin watchtower filter lists projects missing a description, any status", ctx do
      described =
        project_fixture(nil, ctx.owner, %{
          "name" => "Described",
          "short_description" => "s",
          "detailed_description" => "d"
        })

      lv =
        mount_as(
          ctx.conn,
          ctx.owner,
          projects_path(ctx.org) <> "?watchtower=missing_descriptions"
        )

      assert has_element?(lv, "#project-#{ctx.active.id}")
      assert has_element?(lv, "#project-#{ctx.old.id}")
      refute has_element?(lv, "#project-#{described.id}")
      assert has_element?(lv, "span", "Showing: projects missing descriptions")

      lv |> element("#clear-watchtower-filter") |> render_click()
      refute has_element?(lv, "span", "Showing: projects missing descriptions")
      assert has_element?(lv, "#project-#{described.id}")
    end

    test "member: the watchtower parameter is ignored", ctx do
      {:ok, _} = Portfolio.add_collaborator(ctx.active.id, ctx.member.id, "viewer")

      described =
        project_fixture(
          ctx.active |> Repo.preload(:customer) |> Map.fetch!(:customer),
          ctx.owner,
          %{
            "name" => "Described",
            "short_description" => "s",
            "detailed_description" => "d"
          }
        )

      {:ok, _} = Portfolio.add_collaborator(described.id, ctx.member.id, "viewer")

      lv =
        mount_as(
          ctx.conn,
          ctx.member,
          projects_path(ctx.org) <> "?watchtower=missing_descriptions"
        )

      assert has_element?(lv, "#project-#{described.id}")
      refute has_element?(lv, "span", "Showing: projects missing descriptions")
    end
  end

  describe "visibility" do
    setup :setup_org

    test "admin sees all projects; a member only collaborations; a stranger none", ctx do
      customer = customer_fixture(ctx.org)
      shared = project_fixture(customer, ctx.owner, %{"name" => "Shared"})
      private = project_fixture(customer, ctx.owner, %{"name" => "Private"})
      {:ok, _} = Portfolio.add_collaborator(shared.id, ctx.member.id, "viewer")
      stranger = user_fixture()
      _ = membership_fixture(stranger, ctx.org, "member")

      admin_lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))
      assert has_element?(admin_lv, "#project-#{shared.id}")
      assert has_element?(admin_lv, "#project-#{private.id}")

      member_lv = mount_as(ctx.conn, ctx.member, projects_path(ctx.org))
      assert has_element?(member_lv, "#project-#{shared.id}")
      refute has_element?(member_lv, "#project-#{private.id}")

      stranger_lv = mount_as(ctx.conn, stranger, projects_path(ctx.org))
      refute has_element?(stranger_lv, "#project-#{shared.id}")
      refute has_element?(stranger_lv, "#project-#{private.id}")
      assert has_element?(stranger_lv, "p", "No projects yet")
    end

    test "projects of another organization are never listed, even for its admin elsewhere",
         ctx do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner, %{"name" => "Foreign"})
      mine = project_fixture(nil, ctx.owner, %{"name" => "Mine"})

      lv = mount_as(ctx.conn, ctx.owner, projects_path(ctx.org))

      assert has_element?(lv, "#project-#{mine.id}")
      refute has_element?(lv, "#project-#{foreign.id}")
    end

    test "a non-collaborator's direct project URL is refused with a redirect and flash", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Secret"})
      index_path = projects_path(ctx.org)

      assert {:error, {:redirect, %{to: ^index_path, flash: %{"error" => flash}}}} =
               live(log_in_user(ctx.conn, ctx.member), index_path <> "/#{project.id}")

      assert flash == "You don't have access to this project."
    end
  end
end
