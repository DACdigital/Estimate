defmodule EstimateWeb.OAuthAuthorizeTest do
  use EstimateWeb.ConnCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.MCP.OAuth
  alias Estimate.Organizations

  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
  @redirect "https://claude.ai/api/mcp/auth_callback"

  setup :register_and_log_in_org_owner

  setup %{org: org} do
    {:ok, org} = Organizations.update_mcp_settings(org, %{mcp_enabled: true})

    {:ok, client} =
      OAuth.register_client(%{"client_name" => "Claude", "redirect_uris" => [@redirect]})

    %{org: org, client: client}
  end

  defp authorize_params(client, overrides \\ %{}) do
    Map.merge(
      %{
        "client_id" => client.id,
        "redirect_uri" => @redirect,
        "response_type" => "code",
        "code_challenge" => @challenge,
        "code_challenge_method" => "S256",
        "resource" => EstimateWeb.MCPServer.mcp_url(),
        "state" => "xyz"
      },
      overrides
    )
  end

  test "anonymous user is sent to login and returns", %{client: client} do
    conn = build_conn() |> get(~p"/oauth/authorize?#{authorize_params(client)}")
    assert redirected_to(conn) == ~p"/users/log_in"
    assert get_session(conn, :user_return_to) =~ "/oauth/authorize?"
  end

  test "consent page anchors on the redirect host and labels the client name as self-declared",
       %{conn: conn, client: client, org: org} do
    html = conn |> get(~p"/oauth/authorize?#{authorize_params(client)}") |> html_response(200)

    assert html =~ ~r|<h1[^>]*>\s*Connect to claude\.ai\s*</h1>|
    assert html =~ "An app calling itself"
    assert html =~ "“Claude”"
    assert html =~ org.name
    refute html =~ ~r|<h1[^>]*>\s*Connect Claude\s*</h1>|
  end

  test "consent page renders a hostile client name escaped, never as markup", %{conn: conn} do
    {:ok, evil} =
      OAuth.register_client(%{
        "client_name" => "<b onmouseover=alert(1)>claude.ai</b>",
        "redirect_uris" => [@redirect]
      })

    html = conn |> get(~p"/oauth/authorize?#{authorize_params(evil)}") |> html_response(200)

    assert html =~ "&lt;b onmouseover=alert(1)&gt;claude.ai&lt;/b&gt;"
    refute html =~ "<b onmouseover=alert(1)>"
    assert html =~ ~r|<h1[^>]*>\s*Connect to claude\.ai\s*</h1>|
  end

  test "consent GET widens form-action to the client's redirect origin; other pages keep the default",
       %{conn: conn, client: client} do
    consent_conn = get(conn, ~p"/oauth/authorize?#{authorize_params(client)}")
    [csp] = get_resp_header(consent_conn, "content-security-policy")
    assert csp =~ "form-action 'self' https://claude.ai"

    other_conn = get(build_conn(), ~p"/users/log_in")
    [other_csp] = get_resp_header(other_conn, "content-security-policy")
    assert String.ends_with?(other_csp, "form-action 'self'")
  end

  test "unknown client or unmatched redirect renders error page, never redirects", %{
    conn: conn,
    client: client
  } do
    conn1 =
      get(
        conn,
        ~p"/oauth/authorize?#{authorize_params(client, %{"client_id" => Ecto.UUID.generate()})}"
      )

    assert html_response(conn1, 400) =~ "authorization request"

    conn2 =
      get(
        conn,
        ~p"/oauth/authorize?#{authorize_params(client, %{"redirect_uri" => "https://evil.com/cb"})}"
      )

    assert html_response(conn2, 400)
  end

  test "missing/invalid PKCE or wrong resource redirects with error", %{
    conn: conn,
    client: client
  } do
    for overrides <- [
          %{"code_challenge" => ""},
          %{"code_challenge_method" => "plain"},
          %{"resource" => "https://other.example/mcp"}
        ] do
      conn2 = get(conn, ~p"/oauth/authorize?#{authorize_params(client, overrides)}")
      assert redirected_to(conn2) =~ @redirect
      assert redirected_to(conn2) =~ "error=invalid_request"
      assert redirected_to(conn2) =~ "state=xyz"
    end
  end

  test "approve mints a code bound to the chosen org", %{conn: conn, client: client, org: org} do
    params =
      authorize_params(client)
      |> Map.put("organization_id", org.id)
      |> Map.put("decision", "approve")

    conn = post(conn, ~p"/oauth/authorize", params)

    assert redirected_to(conn) =~ @redirect <> "?"

    assert %{"code" => code, "state" => "xyz"} =
             URI.decode_query(URI.parse(redirected_to(conn)).query)

    assert {:ok, %{access_token: access_token}} =
             OAuth.exchange_code(code, %{
               client_id: client.id,
               redirect_uri: @redirect,
               code_verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
               resource: EstimateWeb.MCPServer.mcp_url()
             })

    assert {:ok, %{organization_id: org_id}} = OAuth.verify_access_token(access_token)
    assert org_id == org.id
  end

  test "approve binds the code to the chosen org, not just the first mcp-enabled one", %{
    conn: conn,
    client: client,
    user: user,
    org: first_org
  } do
    second_org = organization_fixture()
    membership_fixture(user, second_org, "member")
    {:ok, second_org} = Organizations.update_mcp_settings(second_org, %{mcp_enabled: true})

    # user is now a member of two mcp-enabled orgs: first_org (from setup,
    # created first) and second_org (created here, second). Approving with
    # second_org.id must bind the token to second_org — a regression that
    # bound `hd(mcp_orgs)` instead of the chosen org would still pass the
    # single-org test above but fails this one.
    params =
      authorize_params(client)
      |> Map.put("organization_id", second_org.id)
      |> Map.put("decision", "approve")

    conn = post(conn, ~p"/oauth/authorize", params)

    assert %{"code" => code, "state" => "xyz"} =
             URI.decode_query(URI.parse(redirected_to(conn)).query)

    assert {:ok, %{access_token: access_token}} =
             OAuth.exchange_code(code, %{
               client_id: client.id,
               redirect_uri: @redirect,
               code_verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
               resource: EstimateWeb.MCPServer.mcp_url()
             })

    assert {:ok, %{organization_id: org_id}} = OAuth.verify_access_token(access_token)
    assert org_id == second_org.id
    refute org_id == first_org.id
  end

  test "deny redirects with access_denied", %{conn: conn, client: client, org: org} do
    params =
      authorize_params(client)
      |> Map.put("organization_id", org.id)
      |> Map.put("decision", "deny")

    conn = post(conn, ~p"/oauth/authorize", params)
    assert redirected_to(conn) =~ "error=access_denied"
  end

  test "orgs with MCP disabled are not offered", %{conn: conn, client: client, org: org} do
    {:ok, _} = Organizations.update_mcp_settings(org, %{mcp_enabled: false})
    html = conn |> get(~p"/oauth/authorize?#{authorize_params(client)}") |> html_response(200)
    refute html =~ org.name
    assert html =~ "No organization"
  end

  test "approve with a foreign org id is rejected", %{conn: conn, client: client} do
    %{organization: other_org} = user_with_organization_fixture()
    # mcp_enabled: true so the ONLY reason this can be rejected is that the
    # session user isn't a member — isolates cross-org membership enforcement
    # from a buggy validate_org that merely checks "is some mcp-enabled org".
    {:ok, other_org} = Organizations.update_mcp_settings(other_org, %{mcp_enabled: true})

    params =
      authorize_params(client)
      |> Map.put("organization_id", other_org.id)
      |> Map.put("decision", "approve")

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "invalid_request"
    refute Map.has_key?(query, "code")
  end

  test "approve with a member org that has MCP disabled is rejected", %{
    conn: conn,
    client: client,
    user: user
  } do
    other_org = organization_fixture()
    membership_fixture(user, other_org)

    params =
      authorize_params(client)
      |> Map.put("organization_id", other_org.id)
      |> Map.put("decision", "approve")

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "invalid_request"
    refute Map.has_key?(query, "code")
  end

  test "approve without an organization_id is rejected", %{conn: conn, client: client} do
    params =
      authorize_params(client)
      |> Map.put("decision", "approve")

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "invalid_request"
    refute Map.has_key?(query, "code")
  end

  test "approve with a missing decision is treated as deny (fail-safe)", %{
    conn: conn,
    client: client,
    org: org
  } do
    params =
      authorize_params(client)
      |> Map.put("organization_id", org.id)

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "access_denied"
    refute Map.has_key?(query, "code")
  end

  test "approve with a garbage decision is treated as deny (fail-safe)", %{
    conn: conn,
    client: client,
    org: org
  } do
    params =
      authorize_params(client)
      |> Map.put("organization_id", org.id)
      |> Map.put("decision", "garbage")

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "access_denied"
    refute Map.has_key?(query, "code")
  end

  test "a bracket-array state param is dropped instead of crashing the redirect", %{
    conn: conn,
    client: client
  } do
    base =
      authorize_params(client, %{"resource" => "https://other.example/mcp"})
      |> Map.delete("state")
      |> URI.encode_query()

    conn = get(conn, "/oauth/authorize?" <> base <> "&state[]=a")

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "invalid_request"
    refute Map.has_key?(query, "state")
  end

  test "a map-shaped state param renders the consent page instead of 500ing", %{
    conn: conn,
    client: client
  } do
    # An otherwise-valid request (so show/2 reaches the consent render, not
    # the error/redirect branches) with state[k]=v, which Plug parses to a
    # map. The consent template renders each param into a hidden input's
    # `value={...}` -- a map has no Phoenix.HTML.Safe impl and used to 500.
    base =
      authorize_params(client)
      |> Map.delete("state")
      |> URI.encode_query()

    conn = get(conn, "/oauth/authorize?" <> base <> "&state[k]=v")

    assert html_response(conn, 200) =~ "Claude"
  end

  test "consent lists read scope only by default", %{conn: conn, client: client} do
    html = conn |> get(~p"/oauth/authorize?#{authorize_params(client)}") |> html_response(200)
    assert html =~ "Read your estimation data"
    refute html =~ "Create and edit customers"
    refute html =~ "read-only"
  end

  test "consent lists write scope when requested and the code carries it", %{
    conn: conn,
    client: client,
    org: org
  } do
    params = authorize_params(client, %{"scope" => "mcp:read mcp:write"})
    html = conn |> get(~p"/oauth/authorize?#{params}") |> html_response(200)
    assert html =~ "Create and edit customers, projects and estimations as you"
    assert html =~ ~s(name="scope")
    # Client already asked for write: no opt-in checkbox to grant something
    # it already requested.
    refute html =~ ~s(name="grant_write")

    conn =
      post(
        conn,
        ~p"/oauth/authorize",
        Map.merge(params, %{"decision" => "approve", "organization_id" => org.id})
      )

    assert redirected_to(conn) =~ "code=est_ac_"

    assert %Estimate.MCP.OAuth.Code{scope: "mcp:read mcp:write"} =
             Estimate.Repo.one!(Estimate.MCP.OAuth.Code)
  end

  test "unknown scope is an invalid_scope error redirect", %{conn: conn, client: client} do
    conn = get(conn, ~p"/oauth/authorize?#{authorize_params(client, %{"scope" => "mcp:admin"})}")
    assert redirected_to(conn) =~ "error=invalid_scope"
    assert redirected_to(conn) =~ "state=xyz"
  end

  test "consent shows a write opt-in checkbox when the client only requested read", %{
    conn: conn,
    client: client
  } do
    html = conn |> get(~p"/oauth/authorize?#{authorize_params(client)}") |> html_response(200)
    assert html =~ ~s(name="grant_write")
    assert html =~ ~s(value="true")

    assert html =~
             "Also allow this app to create and edit customers, projects and estimations as you"
  end

  test "ticking the write checkbox grants mcp:write even though the client requested read only",
       %{conn: conn, client: client, org: org} do
    params =
      authorize_params(client)
      |> Map.merge(%{
        "decision" => "approve",
        "organization_id" => org.id,
        "grant_write" => "true"
      })

    conn = post(conn, ~p"/oauth/authorize", params)

    assert redirected_to(conn) =~ "code=est_ac_"

    assert %Estimate.MCP.OAuth.Code{scope: "mcp:read mcp:write"} =
             Estimate.Repo.one!(Estimate.MCP.OAuth.Code)
  end

  test "leaving the write checkbox unticked keeps the grant read-only", %{
    conn: conn,
    client: client,
    org: org
  } do
    params =
      authorize_params(client)
      |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

    conn = post(conn, ~p"/oauth/authorize", params)

    assert redirected_to(conn) =~ "code=est_ac_"

    assert %Estimate.MCP.OAuth.Code{scope: "mcp:read"} =
             Estimate.Repo.one!(Estimate.MCP.OAuth.Code)
  end

  test "grant_write=true cannot rescue an unknown scope param; scope validation runs first", %{
    conn: conn,
    client: client,
    org: org
  } do
    params =
      authorize_params(client, %{"scope" => "mcp:admin"})
      |> Map.merge(%{
        "decision" => "approve",
        "organization_id" => org.id,
        "grant_write" => "true"
      })

    conn = post(conn, ~p"/oauth/authorize", params)

    query = URI.decode_query(URI.parse(redirected_to(conn)).query)
    assert query["error"] == "invalid_scope"
    refute Map.has_key?(query, "code")
  end

  describe "refusals never mint a code" do
    defp code_count, do: Estimate.Repo.aggregate(Estimate.MCP.OAuth.Code, :count)

    test "approve with an unknown client renders the error page, never a redirect", %{
      conn: conn,
      client: client,
      org: org
    } do
      before = code_count()

      params =
        authorize_params(client, %{"client_id" => Ecto.UUID.generate()})
        |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

      conn = post(conn, ~p"/oauth/authorize", params)

      assert html_response(conn, 400) =~ "not recognized"
      assert code_count() == before
    end

    test "approve with a redirect_uri the client did not register renders the error page", %{
      conn: conn,
      client: client,
      org: org
    } do
      before = code_count()

      params =
        authorize_params(client, %{"redirect_uri" => "https://evil.example/cb"})
        |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

      conn = post(conn, ~p"/oauth/authorize", params)

      assert html_response(conn, 400) =~ "not recognized"
      assert code_count() == before
    end

    test "deny with an unknown client renders the error page instead of redirecting", %{
      conn: conn,
      client: client
    } do
      params =
        authorize_params(client, %{"client_id" => Ecto.UUID.generate()})
        |> Map.put("decision", "deny")

      conn = post(conn, ~p"/oauth/authorize", params)

      assert html_response(conn, 400) =~ "not recognized"
    end

    test "a request without client_id or redirect_uri is an error page", %{conn: conn} do
      assert conn |> get(~p"/oauth/authorize") |> html_response(400) =~ "not recognized"
      assert conn |> post(~p"/oauth/authorize", %{}) |> html_response(400) =~ "not recognized"
    end

    test "approve with a broken PKCE challenge redirects with invalid_request", %{
      conn: conn,
      client: client,
      org: org
    } do
      before = code_count()

      params =
        authorize_params(client, %{"code_challenge" => "short"})
        |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

      conn = post(conn, ~p"/oauth/authorize", params)

      query = URI.decode_query(URI.parse(redirected_to(conn)).query)
      assert query["error"] == "invalid_request"
      assert query["state"] == "xyz"
      assert code_count() == before
    end

    test "approve for another resource than this server's MCP URL is refused", %{
      conn: conn,
      client: client,
      org: org
    } do
      before = code_count()

      params =
        authorize_params(client, %{"resource" => "https://other.example/mcp"})
        |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

      conn = post(conn, ~p"/oauth/authorize", params)

      assert URI.decode_query(URI.parse(redirected_to(conn)).query)["error"] == "invalid_request"
      assert code_count() == before
    end

    test "a response_type other than code is invalid_request", %{conn: conn, client: client} do
      conn =
        get(conn, ~p"/oauth/authorize?#{authorize_params(client, %{"response_type" => "token"})}")

      assert redirected_to(conn) =~ @redirect
      assert URI.decode_query(URI.parse(redirected_to(conn)).query)["error"] == "invalid_request"
    end

    test "approve with an unknown scope is invalid_scope, not a code", %{
      conn: conn,
      client: client,
      org: org
    } do
      before = code_count()

      params =
        authorize_params(client, %{"scope" => "mcp:admin"})
        |> Map.merge(%{"decision" => "approve", "organization_id" => org.id})

      conn = post(conn, ~p"/oauth/authorize", params)

      assert URI.decode_query(URI.parse(redirected_to(conn)).query)["error"] == "invalid_scope"
      assert code_count() == before
    end
  end

  test "consent for a loopback client on a custom port widens form-action to that exact origin",
       %{conn: conn} do
    {:ok, local} =
      OAuth.register_client(%{
        "client_name" => "CLI",
        "redirect_uris" => ["http://localhost/callback"]
      })

    redirect = "http://localhost:3118/callback"

    conn =
      get(conn, ~p"/oauth/authorize?#{authorize_params(local, %{"redirect_uri" => redirect})}")

    html = html_response(conn, 200)
    [csp] = get_resp_header(conn, "content-security-policy")

    assert csp =~ "form-action 'self' http://localhost:3118"
    refute csp =~ "http://localhost:3118/"
    assert html =~ "local address on your computer"
  end
end
