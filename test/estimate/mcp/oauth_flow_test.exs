defmodule Estimate.MCP.OAuthFlowTest do
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.MCP.OAuth
  alias Estimate.MCP.OAuth.Token
  alias Estimate.Organizations

  @verifier "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
  @resource "http://localhost:4000/mcp"
  @redirect "https://claude.ai/api/mcp/auth_callback"

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    {:ok, org} = Organizations.update_mcp_settings(org, %{mcp_enabled: true})

    {:ok, client} =
      OAuth.register_client(%{"client_name" => "Claude", "redirect_uris" => [@redirect]})

    %{user: user, org: org, client: client}
  end

  defp mint_code(ctx) do
    {:ok, code} =
      OAuth.create_code(%{
        client_id: ctx.client.id,
        user_id: ctx.user.id,
        organization_id: ctx.org.id,
        redirect_uri: @redirect,
        code_challenge: @challenge,
        resource: @resource
      })

    code
  end

  defp mint_code(ctx, extra) do
    {:ok, code} =
      OAuth.create_code(
        Map.merge(
          %{
            client_id: ctx.client.id,
            user_id: ctx.user.id,
            organization_id: ctx.org.id,
            redirect_uri: @redirect,
            code_challenge: @challenge,
            resource: @resource
          },
          extra
        )
      )

    code
  end

  defp exchange(ctx, code, overrides \\ %{}) do
    OAuth.exchange_code(
      code,
      Map.merge(
        %{
          client_id: ctx.client.id,
          redirect_uri: @redirect,
          code_verifier: @verifier,
          resource: @resource
        },
        overrides
      )
    )
  end

  describe "code exchange" do
    test "happy path issues working tokens", ctx do
      code = mint_code(ctx)
      assert String.starts_with?(code, "est_ac_")

      assert {:ok, %{access_token: at, refresh_token: rt, expires_in: 3600}} = exchange(ctx, code)
      assert String.starts_with?(at, "est_at_")
      assert String.starts_with?(rt, "est_rt_")

      assert {:ok, %{user_id: uid, organization_id: oid, role: "owner"}} =
               OAuth.verify_access_token(at)

      assert uid == ctx.user.id
      assert oid == ctx.org.id
    end

    test "wrong verifier, redirect, client or resource => invalid_grant", ctx do
      for overrides <- [
            %{code_verifier: "wrong-verifier-wrong-verifier-wrong-verifierAA"},
            %{redirect_uri: "https://claude.ai/other"},
            %{client_id: Ecto.UUID.generate()},
            %{resource: "http://localhost:4000/other"}
          ] do
        code = mint_code(ctx)
        assert {:error, :invalid_grant} = exchange(ctx, code, overrides)
      end
    end

    test "code is single-use; replay revokes issued tokens", ctx do
      code = mint_code(ctx)
      assert {:ok, %{access_token: at}} = exchange(ctx, code)
      assert {:error, :invalid_grant} = exchange(ctx, code)
      assert {:error, :invalid_key} = OAuth.verify_access_token(at)
    end

    test "expired code rejected", ctx do
      code = mint_code(ctx)
      hash = :crypto.hash(:sha256, code)
      past = DateTime.utc_now() |> DateTime.add(-121) |> DateTime.truncate(:second)

      Repo.update_all(from(c in OAuth.Code, where: c.code_hash == ^hash),
        set: [expires_at: past]
      )

      assert {:error, :invalid_grant} = exchange(ctx, code)
    end

    test "replay after rotation kills the whole family, not just the original token", ctx do
      code = mint_code(ctx)
      assert {:ok, %{access_token: at1, refresh_token: rt1}} = exchange(ctx, code)

      assert {:ok, %{access_token: at2}} = OAuth.refresh_tokens(rt1, ctx.client.id)

      # Replaying the ORIGINAL, already-consumed code must kill every token
      # the code's family ever produced -- including at2, minted by a
      # rotation that happened after the code was first exchanged (rotate/1
      # carries the same code_id forward onto every descendant). A sweep
      # that revoked only the code's immediate token row would leave at2
      # alive; the fix routes through revoke_family/1 (by the family_id(s)
      # tied to this code_id) instead.
      assert {:error, :invalid_grant} = exchange(ctx, code)

      assert {:error, :invalid_key} = OAuth.verify_access_token(at1)
      assert {:error, :invalid_key} = OAuth.verify_access_token(at2)
    end
  end

  describe "refresh rotation" do
    test "rotates and old refresh reuse kills the family", ctx do
      {:ok, %{access_token: at1, refresh_token: rt1}} = exchange(ctx, mint_code(ctx))

      assert {:ok, %{access_token: at2, refresh_token: rt2}} =
               OAuth.refresh_tokens(rt1, ctx.client.id)

      assert at2 != at1 and rt2 != rt1
      assert {:ok, _} = OAuth.verify_access_token(at2)

      # reuse of the rotated refresh token => whole family dead
      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt1, ctx.client.id)
      assert {:error, :invalid_key} = OAuth.verify_access_token(at2)
      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt2, ctx.client.id)
    end

    test "wrong client on refresh => invalid_grant", ctx do
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))
      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, Ecto.UUID.generate())
    end

    test "expired refresh token => invalid_grant", ctx do
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))
      hash = :crypto.hash(:sha256, rt)
      past = DateTime.utc_now() |> DateTime.add(-10) |> DateTime.truncate(:second)

      Repo.update_all(from(t in Token, where: t.refresh_token_hash == ^hash),
        set: [refresh_expires_at: past]
      )

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "org mcp disabled => invalid_grant, not rotated (kill switch honored)", ctx do
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))

      {:ok, _} = Organizations.update_mcp_settings(Repo.reload!(ctx.org), %{mcp_enabled: false})

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "membership removed => invalid_grant, not rotated", ctx do
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))

      Repo.get_by!(Estimate.Accounts.Membership,
        user_id: ctx.user.id,
        organization_id: ctx.org.id
      )
      |> Repo.delete!()

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
    end
  end

  describe "revoke_family blast radius" do
    test "killing a family also revokes a token inserted after the fact", ctx do
      {:ok, %{refresh_token: rt1}} = exchange(ctx, mint_code(ctx))

      assert {:ok, %{refresh_token: rt2, access_token: at2}} =
               OAuth.refresh_tokens(rt1, ctx.client.id)

      family_id = Repo.get_by!(Token, refresh_token_hash: :crypto.hash(:sha256, rt2)).family_id
      future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

      # Simulate a rotation child that lands in the family after the fact —
      # e.g. a concurrent rotation committing mid-kill (the READ COMMITTED
      # snapshot-miss scenario Fix 2 closes with the advisory lock). A live,
      # unrevoked token in the same family, created independently of rt1/rt2.
      late = %Token{
        access_token_hash: :crypto.hash(:sha256, "est_at_" <> Ecto.UUID.generate()),
        refresh_token_hash: :crypto.hash(:sha256, "est_rt_" <> Ecto.UUID.generate()),
        family_id: family_id,
        access_expires_at: future,
        refresh_expires_at: future,
        client_id: ctx.client.id,
        user_id: ctx.user.id,
        organization_id: ctx.org.id
      }

      {:ok, late} = Repo.insert(late)
      refute late.revoked_at

      # Reuse of the already-rotated rt1 => sequential-reuse branch =>
      # revoke_family(family_id). Must sweep every live row in the family,
      # not just the ones this test's own rotation chain produced.
      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt1, ctx.client.id)

      assert {:error, :invalid_key} = OAuth.verify_access_token(at2)
      assert %Token{revoked_at: revoked_at} = Repo.reload!(late)
      refute is_nil(revoked_at)
    end
  end

  describe "verify_access_token/1" do
    test "expired access token => :token_expired", ctx do
      {:ok, %{access_token: at}} = exchange(ctx, mint_code(ctx))
      hash = :crypto.hash(:sha256, at)
      past = DateTime.utc_now() |> DateTime.add(-10) |> DateTime.truncate(:second)

      Repo.update_all(from(t in Token, where: t.access_token_hash == ^hash),
        set: [access_expires_at: past]
      )

      assert {:error, :token_expired} = OAuth.verify_access_token(at)
    end

    test "org toggle off and membership removal kill tokens", ctx do
      {:ok, %{access_token: at}} = exchange(ctx, mint_code(ctx))

      {:ok, _} = Organizations.update_mcp_settings(Repo.reload!(ctx.org), %{mcp_enabled: false})
      assert {:error, :mcp_disabled} = OAuth.verify_access_token(at)

      {:ok, _} = Organizations.update_mcp_settings(Repo.reload!(ctx.org), %{mcp_enabled: true})

      Repo.get_by!(Estimate.Accounts.Membership,
        user_id: ctx.user.id,
        organization_id: ctx.org.id
      )
      |> Repo.delete!()

      assert {:error, :not_a_member} = OAuth.verify_access_token(at)
    end

    test "garbage input => :invalid_key" do
      assert {:error, :invalid_key} = OAuth.verify_access_token("est_at_bogus")
      assert {:error, :invalid_key} = OAuth.verify_access_token("nonsense")
    end
  end

  describe "revoke_for_membership/2" do
    test "removes codes and tokens for the pair, without touching another member's tokens", ctx do
      unused_code = mint_code(ctx)
      {:ok, %{access_token: at}} = exchange(ctx, mint_code(ctx))

      user2 = user_fixture()
      membership_fixture(user2, ctx.org)

      {:ok, code2} =
        OAuth.create_code(%{
          client_id: ctx.client.id,
          user_id: user2.id,
          organization_id: ctx.org.id,
          redirect_uri: @redirect,
          code_challenge: @challenge,
          resource: @resource
        })

      assert {:ok, %{access_token: at2}} =
               OAuth.exchange_code(code2, %{
                 client_id: ctx.client.id,
                 redirect_uri: @redirect,
                 code_verifier: @verifier,
                 resource: @resource
               })

      Repo.without_rls(fn -> OAuth.revoke_for_membership(ctx.user.id, ctx.org.id) end)

      assert {:error, :invalid_key} = OAuth.verify_access_token(at)
      assert {:error, :invalid_grant} = exchange(ctx, unused_code)

      assert {:ok, %{user_id: uid2}} = OAuth.verify_access_token(at2)
      assert uid2 == user2.id
    end

    test "leaves a colleague's pending code and the person's other organizations alone", ctx do
      colleague = user_fixture()
      membership_fixture(colleague, ctx.org)
      colleague_code = mint_code(ctx, %{user_id: colleague.id})

      {:ok, other_org} =
        organization_fixture() |> Organizations.update_mcp_settings(%{mcp_enabled: true})

      membership_fixture(ctx.user, other_org)
      other_code = mint_code(ctx, %{organization_id: other_org.id})

      {:ok, %{access_token: other_at}} =
        exchange(ctx, mint_code(ctx, %{organization_id: other_org.id}))

      Repo.without_rls(fn -> OAuth.revoke_for_membership(ctx.user.id, ctx.org.id) end)

      assert {:ok, _} = OAuth.verify_access_token(other_at)
      assert {:ok, _} = exchange(ctx, colleague_code)
      assert {:ok, _} = exchange(ctx, other_code)
    end
  end

  describe "scope" do
    test "defaults to mcp:read and survives exchange and refresh", ctx do
      code = mint_code(ctx)
      assert {:ok, %{scope: "mcp:read", refresh_token: rt}} = exchange(ctx, code)
      assert {:ok, %{scope: "mcp:read"}} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "write scope is persisted on code and token and verified on the access token", ctx do
      code = mint_code(ctx, %{scope: "mcp:read mcp:write"})

      assert {:ok, %{scope: "mcp:read mcp:write", access_token: at, refresh_token: rt}} =
               exchange(ctx, code)

      assert {:ok, %{scope: "mcp:read mcp:write"}} = OAuth.verify_access_token(at)

      assert {:ok, %{scope: "mcp:read mcp:write", access_token: at2}} =
               OAuth.refresh_tokens(rt, ctx.client.id)

      assert {:ok, %{scope: "mcp:read mcp:write"}} = OAuth.verify_access_token(at2)
    end

    test "create_code raises on an unvalidated scope -- callers must run Scopes.parse/1 first",
         ctx do
      assert_raise ArgumentError, fn -> mint_code(ctx, %{scope: "mcp:admin"}) end
    end
  end

  describe "absolute lifetime" do
    test "refresh is refused 90 days after the original consent even if the sliding window is open",
         ctx do
      code = mint_code(ctx)
      {:ok, %{refresh_token: rt}} = exchange(ctx, code)

      # backdate the originating code to 91 days ago
      old = DateTime.utc_now() |> DateTime.add(-91, :day) |> DateTime.truncate(:second)
      Repo.update_all(Estimate.MCP.OAuth.Code, set: [inserted_at: old])

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "refresh still works at 89 days", ctx do
      code = mint_code(ctx)
      {:ok, %{refresh_token: rt}} = exchange(ctx, code)
      old = DateTime.utc_now() |> DateTime.add(-89, :day) |> DateTime.truncate(:second)
      Repo.update_all(Estimate.MCP.OAuth.Code, set: [inserted_at: old])
      assert {:ok, _} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "with no originating code row (code_id nil, e.g. janitor-pruned), the family's own inserted_at is the fallback anchor",
         ctx do
      code = mint_code(ctx)
      {:ok, %{refresh_token: rt}} = exchange(ctx, code)

      # Simulate what a code row's absence looks like once the janitor has
      # pruned it: code_id nilified on the family's token(s) (nilify_all,
      # same effect a real code delete has via the FK).
      Repo.update_all(Token, set: [code_id: nil])

      old = DateTime.utc_now() |> DateTime.add(-91, :day) |> DateTime.truncate(:second)
      Repo.update_all(Token, set: [inserted_at: old])

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
    end

    test "with no originating code row, refresh still works within 89 days of the token's own inserted_at",
         ctx do
      code = mint_code(ctx)
      {:ok, %{refresh_token: rt}} = exchange(ctx, code)

      Repo.update_all(Token, set: [code_id: nil])

      old = DateTime.utc_now() |> DateTime.add(-89, :day) |> DateTime.truncate(:second)
      Repo.update_all(Token, set: [inserted_at: old])

      assert {:ok, _} = OAuth.refresh_tokens(rt, ctx.client.id)
    end
  end

  describe "other people's grants" do
    setup ctx do
      other = user_fixture()
      membership_fixture(other, ctx.org)
      {:ok, tokens} = exchange(ctx, mint_code(ctx, %{user_id: other.id}))
      %{other_tokens: tokens}
    end

    test "replaying a code revokes the grant it opened and no other", ctx do
      code = mint_code(ctx)
      {:ok, _} = exchange(ctx, code)
      assert {:error, :invalid_grant} = exchange(ctx, code)

      assert {:ok, _} = OAuth.verify_access_token(ctx.other_tokens.access_token)
    end

    test "a removed member cannot refresh on a colleague's or their own other membership", ctx do
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))
      membership_fixture(ctx.user, organization_fixture())

      ctx.user.id
      |> Organizations.get_user_membership(ctx.org.id)
      |> Repo.delete!()

      assert {:error, :invalid_grant} = OAuth.refresh_tokens(rt, ctx.client.id)
      assert {:ok, _} = OAuth.refresh_tokens(ctx.other_tokens.refresh_token, ctx.client.id)
    end

    test "the age of another grant does not end this one", ctx do
      old = DateTime.utc_now(:second) |> DateTime.add(-91, :day)
      Repo.update_all(Token, set: [code_id: nil, inserted_at: old])
      {:ok, %{refresh_token: rt}} = exchange(ctx, mint_code(ctx))
      Repo.update_all(Token, set: [code_id: nil])

      assert {:ok, _} = OAuth.refresh_tokens(rt, ctx.client.id)

      assert {:error, :invalid_grant} =
               OAuth.refresh_tokens(ctx.other_tokens.refresh_token, ctx.client.id)
    end
  end
end
