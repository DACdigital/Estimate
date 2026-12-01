defmodule Estimate.MCP.OAuthRefreshRacesTest do
  # Refresh-token rotation under concurrent change. The "other request" is simulated
  # deterministically: a telemetry handler on the Repo's query event runs in the
  # refreshing process right after a chosen statement, and changes the database the way a
  # concurrent request would have. Handlers are global, hence async: false.
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.MCP.OAuth
  alias Estimate.MCP.OAuth.{Code, Token}
  alias Estimate.Organizations

  @verifier "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
  @resource "http://localhost:4000/mcp"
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
        resource: @resource
      })

    {:ok, tokens} =
      OAuth.exchange_code(code, %{
        client_id: client.id,
        redirect_uri: @redirect,
        code_verifier: @verifier,
        resource: @resource
      })

    %{user: user, org: org, client: client, tokens: tokens}
  end

  @doc false
  # Telemetry handler: once per test, in the process that ran the statement, run
  # `action` right after the first statement whose SQL contains `needle`.
  def hook(_event, _measurements, %{query: sql}, %{owner: owner, needle: needle, action: action}) do
    if self() == owner and String.contains?(sql, needle) and Process.get(:race_fired) != true do
      Process.put(:race_fired, true)
      action.()
    end

    :ok
  end

  defp after_statement(needle, action) do
    id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        id,
        [:estimate, :repo, :query],
        &__MODULE__.hook/4,
        %{owner: self(), needle: needle, action: action}
      )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp family_of(refresh_token) do
    Repo.get_by!(Token, refresh_token_hash: :crypto.hash(:sha256, refresh_token)).family_id
  end

  test "the token vanishes between the lookup and the rotation lock: refused, nothing issued",
       %{client: client, tokens: tokens} do
    # No originating code row either (code_id nil), so the lifetime check falls back to
    # the family's own tokens, which the "concurrent request" has just deleted too.
    Repo.update_all(Token, set: [code_id: nil])
    after_statement(~s(FROM "oauth_tokens"), fn -> Repo.delete_all(Token) end)

    assert {:error, :invalid_grant} = OAuth.refresh_tokens(tokens.refresh_token, client.id)

    assert Repo.aggregate(Token, :count) == 0
  end

  test "another refresh rotated the token after our lookup: refused and the whole family is revoked",
       %{user: user, org: org, client: client, tokens: tokens} do
    family_id = family_of(tokens.refresh_token)
    future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

    # What the winning concurrent rotation leaves behind, committed after our unlocked
    # read and before our locked re-check: our token revoked, a live child.
    after_statement(~s(FROM "oauth_tokens"), fn ->
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      Repo.update_all(Token, set: [revoked_at: now])

      Repo.insert!(%Token{
        access_token_hash: :crypto.hash(:sha256, "est_at_" <> Ecto.UUID.generate()),
        refresh_token_hash: :crypto.hash(:sha256, "est_rt_" <> Ecto.UUID.generate()),
        family_id: family_id,
        access_expires_at: future,
        refresh_expires_at: future,
        client_id: client.id,
        user_id: user.id,
        organization_id: org.id
      })
    end)

    assert {:error, :invalid_grant} = OAuth.refresh_tokens(tokens.refresh_token, client.id)

    tokens_after = Repo.all(Token)
    assert length(tokens_after) == 2
    assert Enum.all?(tokens_after, &(not is_nil(&1.revoked_at)))
    assert {:error, :invalid_key} = OAuth.verify_access_token(tokens.access_token)
  end

  test "the originating code row is pruned after our lookup: the family's own age still caps the grant",
       %{client: client, tokens: tokens} do
    old = DateTime.utc_now() |> DateTime.add(-91, :day) |> DateTime.truncate(:second)
    Repo.update_all(Token, set: [inserted_at: old])

    after_statement(~s(FROM "oauth_tokens"), fn -> Repo.delete_all(Code) end)

    assert {:error, :invalid_grant} = OAuth.refresh_tokens(tokens.refresh_token, client.id)

    # not rotated: still just the one token, and no replacement was minted
    assert Repo.aggregate(Token, :count) == 1
  end
end
