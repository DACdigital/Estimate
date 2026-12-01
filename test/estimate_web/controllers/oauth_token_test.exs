defmodule EstimateWeb.OAuthTokenTest do
  use EstimateWeb.ConnCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.MCP.OAuth
  alias Estimate.Organizations

  @verifier "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
  @redirect "https://claude.ai/api/mcp/auth_callback"

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    {:ok, org} = Organizations.update_mcp_settings(org, %{mcp_enabled: true})
    {:ok, client} = OAuth.register_client(%{"redirect_uris" => [@redirect]})

    {:ok, code} =
      OAuth.create_code(%{
        client_id: client.id,
        user_id: user.id,
        organization_id: org.id,
        redirect_uri: @redirect,
        code_challenge: @challenge,
        resource: EstimateWeb.MCPServer.mcp_url()
      })

    %{client: client, code: code}
  end

  defp post_form(conn, params) do
    conn
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(~p"/oauth/token", URI.encode_query(params))
  end

  test "authorization_code grant over form-urlencoded", %{conn: conn, client: client, code: code} do
    conn =
      post_form(conn, %{
        grant_type: "authorization_code",
        code: code,
        client_id: client.id,
        redirect_uri: @redirect,
        code_verifier: @verifier,
        resource: EstimateWeb.MCPServer.mcp_url()
      })

    body = json_response(conn, 200)
    assert body["token_type"] == "Bearer"
    assert body["expires_in"] == 3600
    assert String.starts_with?(body["access_token"], "est_at_")
    assert String.starts_with?(body["refresh_token"], "est_rt_")
    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  test "refresh_token grant rotates; reuse => invalid_grant", %{
    conn: conn,
    client: client,
    code: code
  } do
    first =
      post_form(conn, %{
        grant_type: "authorization_code",
        code: code,
        client_id: client.id,
        redirect_uri: @redirect,
        code_verifier: @verifier,
        resource: EstimateWeb.MCPServer.mcp_url()
      })
      |> json_response(200)

    second =
      post_form(build_conn(), %{
        grant_type: "refresh_token",
        refresh_token: first["refresh_token"],
        client_id: client.id
      })
      |> json_response(200)

    assert second["refresh_token"] != first["refresh_token"]

    reuse =
      post_form(build_conn(), %{
        grant_type: "refresh_token",
        refresh_token: first["refresh_token"],
        client_id: client.id
      })

    assert %{"error" => "invalid_grant"} = json_response(reuse, 400)
  end

  test "wrong verifier => invalid_grant", %{conn: conn, client: client, code: code} do
    conn =
      post_form(conn, %{
        grant_type: "authorization_code",
        code: code,
        client_id: client.id,
        redirect_uri: @redirect,
        code_verifier: "wrong-verifier-wrong-verifier-wrong-verifierAA",
        resource: EstimateWeb.MCPServer.mcp_url()
      })

    assert %{"error" => "invalid_grant"} = json_response(conn, 400)
  end

  test "unsupported grant type / missing params", %{conn: conn} do
    assert %{"error" => "unsupported_grant_type"} =
             post_form(conn, %{grant_type: "client_credentials"}) |> json_response(400)

    assert %{"error" => "invalid_request"} =
             post_form(build_conn(), %{grant_type: "authorization_code"}) |> json_response(400)
  end

  describe "authorization_code refusals" do
    defp code_params(client, code, overrides \\ %{}) do
      Map.merge(
        %{
          grant_type: "authorization_code",
          code: code,
          client_id: client.id,
          redirect_uri: @redirect,
          code_verifier: @verifier,
          resource: EstimateWeb.MCPServer.mcp_url()
        },
        overrides
      )
    end

    test "a missing parameter is invalid_request", %{client: client, code: code} do
      for key <- ~w(code client_id redirect_uri code_verifier resource)a do
        params = client |> code_params(code) |> Map.delete(key)

        assert %{"error" => "invalid_request"} =
                 build_conn() |> post_form(params) |> json_response(400)
      end
    end

    test "a redirect_uri other than the one the code was issued for is invalid_grant", %{
      conn: conn,
      client: client,
      code: code
    } do
      conn =
        post_form(conn, code_params(client, code, %{redirect_uri: "https://evil.example/cb"}))

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "another client presenting the code is invalid_grant", %{
      conn: conn,
      client: client,
      code: code
    } do
      {:ok, other} = OAuth.register_client(%{"redirect_uris" => [@redirect]})

      conn = post_form(conn, code_params(client, code, %{client_id: other.id}))

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "a different resource than the one the code was issued for is invalid_grant", %{
      conn: conn,
      client: client,
      code: code
    } do
      conn = post_form(conn, code_params(client, code, %{resource: "https://other.example/mcp"}))

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "an expired code is invalid_grant and issues nothing", %{
      conn: conn,
      client: client,
      code: code
    } do
      past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
      Estimate.Repo.update_all(Estimate.MCP.OAuth.Code, set: [expires_at: past])

      conn = post_form(conn, code_params(client, code))

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
      assert Estimate.Repo.aggregate(Estimate.MCP.OAuth.Token, :count) == 0
    end

    test "an unknown code is invalid_grant", %{conn: conn, client: client} do
      conn = post_form(conn, code_params(client, "est_code_unknown"))

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "a wrong verifier burns the code: the right verifier afterwards is refused too", %{
      conn: conn,
      client: client,
      code: code
    } do
      bad =
        code_params(client, code, %{
          code_verifier: "wrong-verifier-wrong-verifier-wrong-verifierAA"
        })

      assert %{"error" => "invalid_grant"} = conn |> post_form(bad) |> json_response(400)

      retry = build_conn() |> post_form(code_params(client, code))
      assert %{"error" => "invalid_grant"} = json_response(retry, 400)
    end

    test "replaying a used code is invalid_grant and kills the tokens it produced", %{
      conn: conn,
      client: client,
      code: code
    } do
      first = conn |> post_form(code_params(client, code)) |> json_response(200)
      assert {:ok, _} = OAuth.verify_access_token(first["access_token"])

      replay = build_conn() |> post_form(code_params(client, code))

      assert %{"error" => "invalid_grant"} = json_response(replay, 400)
      assert {:error, :invalid_key} = OAuth.verify_access_token(first["access_token"])

      assert %{"error" => "invalid_grant"} =
               build_conn()
               |> post_form(%{
                 grant_type: "refresh_token",
                 refresh_token: first["refresh_token"],
                 client_id: client.id
               })
               |> json_response(400)
    end
  end

  describe "refresh_token refusals" do
    defp first_tokens(conn, client, code) do
      conn |> post_form(code_params(client, code)) |> json_response(200)
    end

    test "a missing refresh_token or client_id is invalid_request", %{
      conn: conn,
      client: client,
      code: code
    } do
      first = first_tokens(conn, client, code)

      assert %{"error" => "invalid_request"} =
               build_conn()
               |> post_form(%{grant_type: "refresh_token", client_id: client.id})
               |> json_response(400)

      assert %{"error" => "invalid_request"} =
               build_conn()
               |> post_form(%{grant_type: "refresh_token", refresh_token: first["refresh_token"]})
               |> json_response(400)

      # nothing was rotated by the refused requests
      assert {:ok, _} = OAuth.verify_access_token(first["access_token"])
    end

    test "another client presenting the refresh token is refused and burns nothing", %{
      conn: conn,
      client: client,
      code: code
    } do
      first = first_tokens(conn, client, code)
      {:ok, other} = OAuth.register_client(%{"redirect_uris" => [@redirect]})

      refused =
        build_conn()
        |> post_form(%{
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: other.id
        })

      assert %{"error" => "invalid_grant"} = json_response(refused, 400)

      # the owning client can still refresh: a foreign attempt does not burn the token
      accepted =
        build_conn()
        |> post_form(%{
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: client.id
        })

      assert json_response(accepted, 200)["refresh_token"] != first["refresh_token"]
    end

    test "after the organization turns MCP off the refresh is refused", %{
      conn: conn,
      client: client,
      code: code
    } do
      first = first_tokens(conn, client, code)
      token = Estimate.Repo.get_by!(Estimate.MCP.OAuth.Token, client_id: client.id)
      org = Estimate.Repo.get!(Estimate.Accounts.Organization, token.organization_id)
      {:ok, _} = Organizations.update_mcp_settings(org, %{mcp_enabled: false})

      refused =
        build_conn()
        |> post_form(%{
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: client.id
        })

      assert %{"error" => "invalid_grant"} = json_response(refused, 400)
      assert Estimate.Repo.aggregate(Estimate.MCP.OAuth.Token, :count) == 1
    end
  end
end
