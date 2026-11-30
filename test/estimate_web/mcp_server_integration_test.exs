defmodule EstimateWeb.MCPServerIntegrationTest do
  use Estimate.DataCase, async: false

  import Plug.Conn
  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.MCPFixtures
  import Estimate.MCPTestHelpers

  setup do
    start_supervised!(
      {EstimateWeb.MCPServer,
       transport: {:streamable_http, start: true},
       authorization: EstimateWeb.MCPServer.runtime_authorization()}
    )

    %{user: user, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org, %{"name" => "Acme Corp"})
    {key, _key_struct, org} = mcp_api_key_fixture(user, org)

    # Foreign org data that must never leak
    %{organization: other_org} = user_with_organization_fixture()
    foreign_customer = customer_fixture(other_org, %{"name" => "Foreign Inc"})

    %{key: key, org: org, customer: customer, foreign_customer: foreign_customer}
  end

  defp initialize_session(key) do
    conn = post_mcp(init_body(), [{"authorization", "Bearer " <> key}])

    assert conn.status == 200
    [session_id] = get_resp_header(conn, "mcp-session-id")

    post_mcp(
      %{"jsonrpc" => "2.0", "method" => "notifications/initialized"},
      [{"authorization", "Bearer " <> key}, {"mcp-session-id", session_id}]
    )

    session_id
  end

  defp call_tool(key, session_id, name, args, id \\ 2) do
    conn =
      post_mcp(
        %{
          "jsonrpc" => "2.0",
          "id" => id,
          "method" => "tools/call",
          "params" => %{"name" => name, "arguments" => args}
        },
        [{"authorization", "Bearer " <> key}, {"mcp-session-id", session_id}]
      )

    assert conn.status == 200
    conn.resp_body
  end

  # Clients (claude.ai, Claude Code) keep sending their old `mcp-session-id`
  # after a deploy/restart or idle expiry. anubis_mcp 1.9.x re-creates the
  # session; 1.13+ answers 404. We are held at 1.9.x for this behaviour — if
  # this test fails after a bump, clients error once after every restart.
  test "a request with a never-seen mcp-session-id re-creates the session (200, not 404)",
       %{key: key} do
    unknown_session = "never-seen-" <> Ecto.UUID.generate()

    conn =
      post_mcp(
        %{"jsonrpc" => "2.0", "id" => 7, "method" => "tools/list", "params" => %{}},
        [{"authorization", "Bearer " <> key}, {"mcp-session-id", unknown_session}]
      )

    assert conn.status == 200

    tools =
      conn.resp_body
      |> String.split("data: ", parts: 2)
      |> List.last()
      |> Jason.decode!()
      |> get_in(["result", "tools"])

    assert is_list(tools) and tools != []
  end

  test "tools/list exposes the 29-tool catalog", %{key: key} do
    session_id = initialize_session(key)

    conn =
      post_mcp(
        %{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list", "params" => %{}},
        [{"authorization", "Bearer " <> key}, {"mcp-session-id", session_id}]
      )

    assert conn.status == 200

    tool_names =
      conn.resp_body
      |> String.split("data: ", parts: 2)
      |> List.last()
      |> Jason.decode!()
      |> get_in(["result", "tools"])
      |> Enum.map(& &1["name"])

    assert length(tool_names) == 29

    for tool <- ~w(list_customers get_customer list_projects get_project list_estimations
                   get_estimation list_templates get_template list_role_templates
                   list_currencies search create_customer update_customer create_project
                   update_project create_estimation update_estimation add_estimation_role
                   update_estimation_role add_epic update_epic add_task update_task
                   set_task_effort list_organization_members list_project_members
                   add_project_member update_project_member remove_project_member) do
      assert conn.resp_body =~ ~s("name":"#{tool}")
    end
  end

  test "tools/call list_customers returns own org data over HTTP", %{key: key} do
    session_id = initialize_session(key)
    body = call_tool(key, session_id, "list_customers", %{})

    assert body =~ "Acme Corp"
    refute body =~ "Foreign Inc"
  end

  test "cross-org isolation: foreign customer id → not found", %{
    key: key,
    foreign_customer: foreign
  } do
    session_id = initialize_session(key)
    body = call_tool(key, session_id, "get_customer", %{"id" => foreign.id})

    assert body =~ "customer not found"
    refute body =~ "Foreign Inc"
  end

  test "kill switch: disabling org 401s mid-session", %{key: key, org: org} do
    session_id = initialize_session(key)

    {:ok, _} = Estimate.Organizations.update_mcp_settings(org, %{mcp_enabled: false})

    conn =
      post_mcp(
        %{"jsonrpc" => "2.0", "id" => 3, "method" => "tools/list", "params" => %{}},
        [{"authorization", "Bearer " <> key}, {"mcp-session-id", session_id}]
      )

    assert conn.status == 401
  end

  test "tools/call create_customer writes through the plug", %{key: key, org: org} do
    org = enable_mcp_write(org)
    session_id = initialize_session(key)

    body =
      call_tool(key, session_id, "create_customer", %{"key" => "ACME", "name" => "Acme Corp"})

    refute body =~ ~s("isError":true)
    assert Enum.any?(Estimate.CRM.list_customers(org.id), &(&1.key == "ACME"))
  end

  test "project access tools work end to end through the plug (schema defaults and enum included)",
       %{key: key, org: org} do
    org = enable_mcp_write(org)
    owner = Estimate.Repo.get_by!(Estimate.Accounts.Membership, organization_id: org.id).user_id

    project =
      Estimate.PortfolioFixtures.project_fixture(
        nil,
        Estimate.Repo.get!(Estimate.Accounts.User, owner)
      )

    colleague = user_fixture(%{name: "Cora Colleague"})
    _ = membership_fixture(colleague, org, "member")
    session_id = initialize_session(key)

    roles = fn ->
      project.id |> Estimate.Portfolio.list_collaborators() |> Map.new(&{&1.user_id, &1.role})
    end

    assert call_tool(key, session_id, "list_organization_members", %{}) =~ colleague.email

    # no role given: the schema default must reach the tool
    added =
      call_tool(key, session_id, "add_project_member", %{
        "project_id" => project.id,
        "email" => colleague.email
      })

    refute added =~ ~s("isError":true)
    assert roles.()[colleague.id] == "viewer"

    assert call_tool(key, session_id, "list_project_members", %{"project_id" => project.id}) =~
             colleague.email

    # a role outside the enum is rejected before the tool runs
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        call_tool(key, session_id, "update_project_member", %{
          "project_id" => project.id,
          "email" => colleague.email,
          "role" => "superuser"
        })
      end)

    assert log =~ "expected one of"
    assert roles.()[colleague.id] == "viewer"

    updated =
      call_tool(key, session_id, "update_project_member", %{
        "project_id" => project.id,
        "email" => colleague.email,
        "role" => "editor"
      })

    refute updated =~ ~s("isError":true)
    assert roles.()[colleague.id] == "editor"

    removed =
      call_tool(key, session_id, "remove_project_member", %{
        "project_id" => project.id,
        "email" => colleague.email
      })

    refute removed =~ ~s("isError":true)
    assert roles.() == %{owner => "owner"}
  end
end
