defmodule EstimateWeb.Components.SearchComponentTest do
  # Driven through a real page (the customers list renders the global search in
  # the layout) and scoped to the component's own element ids.
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.Portfolio

  @input "#global-search-input"
  @dropdown "#global-search-dropdown"

  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org, %{"key" => "GRY", "name" => "Gryphonia"})
    project = project_fixture(customer, owner, %{"name" => "Hippogriff portal"})
    estimation = estimation_fixture(project, %{name: "Chimera plan"})

    %{org: org, owner: owner, customer: customer, project: project, estimation: estimation}
  end

  defp mount_as(conn, user, org) do
    {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/org/#{org.id}/customers")
    lv
  end

  defp type(lv, query), do: lv |> element(@input) |> render_keyup(%{"value" => query})

  defp key(lv, key),
    do: lv |> element("#global-search") |> render_hook("navigate_results", %{"key" => key})

  describe "typing" do
    setup :setup_org

    test "nothing is shown before typing or after a single character", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      refute has_element?(lv, @dropdown)

      type(lv, "g")
      refute has_element?(lv, @dropdown)
    end

    test "a customer match renders a typed, linked row with its key as subtitle", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      type(lv, "gryph")

      assert has_element?(lv, "#global-search-result-0", "Customer")
      assert has_element?(lv, "#global-search-result-0", "Gryphonia")
      assert has_element?(lv, "#global-search-result-0", "GRY")

      assert has_element?(
               lv,
               ~s{#global-search-result-0[href="/org/#{ctx.org.id}/customers/#{ctx.customer.id}"]}
             )
    end

    test "a project match links to the project, subtitled with its customer", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      type(lv, "hippo")

      assert has_element?(lv, "#global-search-result-0", "Project")
      assert has_element?(lv, "#global-search-result-0", "Hippogriff portal")
      assert has_element?(lv, "#global-search-result-0", "Gryphonia")

      assert has_element?(
               lv,
               ~s{#global-search-result-0[href="/org/#{ctx.org.id}/projects/#{ctx.project.id}"]}
             )
    end

    test "an estimation match links to its estimator page", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      type(lv, "chimera")

      assert has_element?(lv, "#global-search-result-0", "Estimation")
      assert has_element?(lv, "#global-search-result-0", "Chimera plan")

      assert has_element?(
               lv,
               ~s{#global-search-result-0[href="/org/#{ctx.org.id}/projects/#{ctx.project.id}/estimations/#{ctx.estimation.id}/estimator"]}
             )
    end

    test "a query without matches shows the empty state with the query", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      type(lv, "zzzqqq")

      assert has_element?(lv, @dropdown, ~s(No results for "zzzqqq"))
      refute has_element?(lv, "#global-search-result-0")
    end

    test "results are capped at the default limit of 8", ctx do
      for n <- 1..9, do: customer_fixture(ctx.org, %{"name" => "Orbital station #{n}"})
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      type(lv, "orbital")

      assert has_element?(lv, "#global-search-result-7")
      refute has_element?(lv, "#global-search-result-8")
    end

    test "another organization's data is never returned", ctx do
      %{user: other_owner, organization: other} = user_with_organization_fixture()
      foreign_customer = customer_fixture(other, %{"name" => "Gryphonia Elsewhere"})
      project_fixture(foreign_customer, other_owner, %{"name" => "Hippogriff foreign"})

      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      type(lv, "gryph")

      assert has_element?(lv, "#global-search-result-0", "Gryphonia")
      refute has_element?(lv, @dropdown, "Gryphonia Elsewhere")
      refute has_element?(lv, @dropdown, "Hippogriff foreign")
    end
  end

  describe "visibility and RLS for a plain member" do
    setup :setup_org

    test "a member finds a project they collaborate on", ctx do
      member = user_fixture()
      _ = membership_fixture(member, ctx.org, "member")
      {:ok, _} = Portfolio.add_collaborator(ctx.project.id, member.id, "viewer")

      lv = mount_as(ctx.conn, member, ctx.org)
      type(lv, "hippogriff")

      assert has_element?(lv, @dropdown, "Hippogriff portal")
    end

    test "a member finds no project they do not collaborate on, nor its estimation", ctx do
      member = user_fixture()
      _ = membership_fixture(member, ctx.org, "member")
      {:ok, _} = Portfolio.add_collaborator(ctx.project.id, member.id, "viewer")
      hidden = project_fixture(ctx.customer, ctx.owner, %{"name" => "Hippogriff vault"})
      hidden_est = estimation_fixture(hidden, %{name: "Hippogriff vault plan"})

      lv = mount_as(ctx.conn, member, ctx.org)
      type(lv, "hippogriff")

      assert has_element?(
               lv,
               ~s{#{@dropdown} a[href="/org/#{ctx.org.id}/projects/#{ctx.project.id}"]}
             )

      refute has_element?(lv, ~s{#{@dropdown} a[href="/org/#{ctx.org.id}/projects/#{hidden.id}"]})

      refute has_element?(
               lv,
               ~s{#{@dropdown} a[href$="/estimations/#{hidden_est.id}/estimator"]}
             )
    end

    test "an organization admin finds a project they do not collaborate on", ctx do
      admin = user_fixture()
      _ = membership_fixture(admin, ctx.org, "admin")

      lv = mount_as(ctx.conn, admin, ctx.org)
      type(lv, "hippogriff")

      assert has_element?(
               lv,
               ~s{#{@dropdown} a[href="/org/#{ctx.org.id}/projects/#{ctx.project.id}"]}
             )
    end
  end

  describe "clear, show and hide" do
    setup :setup_org

    test "the clear button resets the query and closes the dropdown", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      type(lv, "gryph")
      assert has_element?(lv, @dropdown)

      lv |> element("#global-search-clear") |> render_click()

      refute has_element?(lv, @dropdown)
      refute has_element?(lv, "#global-search-clear")
      assert has_element?(lv, "#{@input}[value='']")
    end

    test "hide_results closes the dropdown; focus re-opens it for a non-empty query", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      type(lv, "gryph")

      lv |> element("#global-search") |> render_hook("hide_results", %{})
      refute has_element?(lv, @dropdown)

      lv |> element(@input) |> render_focus()
      assert has_element?(lv, @dropdown)
      assert has_element?(lv, "#global-search-result-0")
    end

    test "focus with an empty query keeps the dropdown closed", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      lv |> element(@input) |> render_focus()

      refute has_element?(lv, @dropdown)
    end

    test "clicking a result fires hide_results, closing the dropdown", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      type(lv, "gryph")

      lv |> element("#global-search-result-0") |> render_click()

      refute has_element?(lv, @dropdown)
    end
  end

  describe "keyboard navigation (events pushed by the SearchFocus hook)" do
    setup :setup_org

    setup ctx do
      customer_fixture(ctx.org, %{"name" => "Gryphonia Two", "key" => "GR2"})
      %{lv: mount_as(ctx.conn, ctx.owner, ctx.org)}
    end

    test "arrow keys move the highlight and clamp at both ends", %{lv: lv} do
      type(lv, "gryph")
      assert has_element?(lv, "#global-search-result-0.bg-base-200")
      assert has_element?(lv, "#global-search-result-1")

      key(lv, "ArrowDown")
      assert has_element?(lv, "#global-search-result-1.bg-base-200")
      refute has_element?(lv, "#global-search-result-0.bg-base-200")

      for _ <- 1..5, do: key(lv, "ArrowDown")
      last = Enum.find(8..0//-1, &has_element?(lv, "#global-search-result-#{&1}"))
      assert has_element?(lv, "#global-search-result-#{last}.bg-base-200")

      for _ <- 1..5, do: key(lv, "ArrowUp")
      assert has_element?(lv, "#global-search-result-0.bg-base-200")
    end

    test "Enter navigates to the highlighted result", %{lv: lv, org: org} do
      type(lv, "gryph")
      key(lv, "ArrowDown")

      key(lv, "Enter")

      {path, _flash} = assert_redirect(lv)
      assert path =~ ~r{^/org/#{org.id}/(customers|projects)/}
    end

    test "Enter on the first result opens exactly that result's page", %{lv: lv} do
      type(lv, "gryphonia two")

      key(lv, "Enter")

      {path, _flash} = assert_redirect(lv)
      assert path =~ "/customers/"
    end

    test "Enter without results does not navigate", %{lv: lv, org: org} do
      type(lv, "zzzqqq")

      key(lv, "Enter")

      refute_redirected(lv, ~p"/org/#{org.id}/customers")
    end

    test "Escape closes the dropdown; an unrelated key changes nothing", %{lv: lv} do
      type(lv, "gryph")

      key(lv, "a")
      assert has_element?(lv, @dropdown)

      key(lv, "Escape")
      refute has_element?(lv, @dropdown)
    end

    # The input also reports the keyup of these keys, with the text unchanged.
    test "the keyup after an arrow or Escape changes nothing", %{lv: lv} do
      type(lv, "gryph")

      key(lv, "ArrowDown")
      type(lv, "gryph")
      assert has_element?(lv, "#global-search-result-1.bg-base-200")

      key(lv, "Escape")
      type(lv, "gryph")
      refute has_element?(lv, @dropdown)

      type(lv, "gryphonia")
      assert has_element?(lv, @dropdown)
    end
  end
end
