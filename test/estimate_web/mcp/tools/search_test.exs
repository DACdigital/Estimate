defmodule EstimateWeb.MCP.Tools.SearchTest do
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.MCPFixtures
  import Estimate.MCPTestHelpers
  import Estimate.{EstimationEngineFixtures, PortfolioFixtures}

  alias EstimateWeb.MCP.Tools.Search

  test "finds indexed entities in own org only" do
    %{user: user, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org, %{"name" => "Zephyr Industries"})
    Estimate.Search.index_customer(customer)

    %{organization: other_org} = user_with_organization_fixture()
    foreign = customer_fixture(other_org, %{"name" => "Zephyr Foreign"})
    Estimate.Search.index_customer(foreign)

    frame = mcp_frame(user, org)
    assert {:reply, response, _} = Search.execute(%{query: "zephyr", limit: 8}, frame)
    refute response.isError

    assert %{"results" => [hit]} = json_content(response)
    assert hit["title"] =~ "Zephyr Industries"
    assert hit["type"] == "customer"
  end

  describe "project access" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      _ = membership_fixture(member, org, "member")
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      customer = customer_fixture(org, %{"name" => "Plinth Partners"})
      hidden = project_fixture(customer, owner, %{"name" => "Gorsebloom rebuild"})
      hidden_est = estimation_fixture(hidden, %{name: "Gorsebloom costing"})

      %{org: org, member: member, admin: admin, hidden: hidden, hidden_est: hidden_est}
    end

    defp hits(user, org, role, query) do
      assert {:reply, response, _} =
               Search.execute(%{query: query, limit: 50}, mcp_frame(user, org, role))

      refute response.isError
      json_content(response)["results"] |> MapSet.new(&{&1["type"], &1["id"]})
    end

    test "a plain member gets no hit for a project they do not collaborate on", ctx do
      assert hits(ctx.member, ctx.org, "member", "gorsebloom") == MapSet.new()
    end

    test "an admin gets the project and its estimation", ctx do
      assert hits(ctx.admin, ctx.org, "admin", "gorsebloom") ==
               MapSet.new([{"project", ctx.hidden.id}, {"estimation", ctx.hidden_est.id}])
    end
  end
end
