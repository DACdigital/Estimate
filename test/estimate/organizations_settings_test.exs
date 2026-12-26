defmodule Estimate.OrganizationsSettingsTest do
  use Estimate.DataCase, async: true

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.{Invite, Membership}
  alias Estimate.Organizations

  defp smtp(extra \\ %{}),
    do:
      Map.merge(
        %{
          "smtp_host" => "smtp.example.com",
          "smtp_from_email" => "a@b.co",
          "smtp_password" => "pw-secret-123"
        },
        extra
      )

  defp set_columns(org, columns) do
    import Ecto.Query

    {1, _} =
      Repo.update_all(from(o in Estimate.Accounts.Organization, where: o.id == ^org.id),
        set: columns
      )

    :ok
  end

  describe "SMTP / API-key secrets" do
    setup do
      %{organization: org} = user_with_organization_fixture()
      %{org: org}
    end

    test "the stored password round-trips and is never kept in the clear", %{org: org} do
      {:ok, org} = Organizations.update_smtp_settings(org, smtp())

      assert Organizations.get_decrypted_smtp_password(org) == "pw-secret-123"
      assert is_binary(org.encrypted_smtp_password)
      refute org.encrypted_smtp_password =~ "pw-secret-123"
      assert org.smtp_key_version == 1
    end

    test "a blank password field keeps the stored secret (form 'leave blank to keep')", %{
      org: org
    } do
      {:ok, org} = Organizations.update_smtp_settings(org, smtp())

      {:ok, org} =
        Organizations.update_smtp_settings(org, %{
          "smtp_password" => "",
          "smtp_host" => "other.example.com"
        })

      assert org.smtp_host == "other.example.com"
      assert Organizations.get_decrypted_smtp_password(Repo.reload!(org)) == "pw-secret-123"
    end

    test "an organization without a nonce or without ciphertext decrypts to nil", %{org: org} do
      {:ok, org} = Organizations.update_smtp_settings(org, smtp())
      stored = Repo.reload!(org)

      # the stored columns are what counts (the struct is only an id)
      set_columns(org, smtp_password_nonce: nil)
      assert Organizations.get_decrypted_smtp_password(org) == nil

      set_columns(org,
        smtp_password_nonce: stored.smtp_password_nonce,
        encrypted_smtp_password: nil
      )

      assert Organizations.get_decrypted_smtp_password(org) == nil

      set_columns(org, encrypted_smtp_password: stored.encrypted_smtp_password)
      assert Organizations.get_decrypted_smtp_password(org) == "pw-secret-123"
    end

    test "a ciphertext that no longer decrypts reads as nil and logs without the secret", %{
      org: org
    } do
      {:ok, org} = Organizations.update_smtp_settings(org, smtp())
      set_columns(org, encrypted_smtp_password: :crypto.strong_rand_bytes(40))

      log = capture_log(fn -> assert Organizations.get_decrypted_smtp_password(org) == nil end)

      assert log =~ "encryption: decrypt failed"
      refute log =~ "pw-secret-123"
    end

    test "mask_smtp_password/1: nil, short and long secrets", %{org: org} do
      assert Organizations.mask_smtp_password(org) == nil

      {:ok, short} =
        Organizations.update_smtp_settings(org, smtp(%{"smtp_password" => "12345678"}))

      assert Organizations.mask_smtp_password(short) == "****"

      {:ok, long} =
        Organizations.update_smtp_settings(org, smtp(%{"smtp_password" => "abcd-middle-wxyz"}))

      assert Organizations.mask_smtp_password(long) == "abcd...wxyz"
    end

    test "mask_api_key/1 masks the OpenRouter key the same way", %{org: org} do
      {:ok, org} =
        Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-v1-abcdef123456"})

      assert Organizations.mask_api_key(org) == "sk-o...3456"
    end

    test "smtp_configured?/1 needs host, from address and a stored password", %{org: org} do
      refute Organizations.smtp_configured?(org)

      {:ok, full} = Organizations.update_smtp_settings(org, smtp())
      assert Organizations.smtp_configured?(full)

      refute Organizations.smtp_configured?(%{full | smtp_host: ""})
      refute Organizations.smtp_configured?(%{full | smtp_host: nil})
      refute Organizations.smtp_configured?(%{full | smtp_from_email: ""})
      refute Organizations.smtp_configured?(%{full | encrypted_smtp_password: nil})
    end

    test "an empty API-key param never clears the stored key (cast turns \"\" into nil)", %{
      org: org
    } do
      {:ok, org} = Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-keep"})

      {:ok, org} =
        Organizations.update_ai_settings(org, %{
          "openrouter_api_key" => "",
          "openrouter_model" => "acme/model"
        })

      assert org.openrouter_model == "acme/model"
      assert Organizations.get_decrypted_api_key(Repo.reload!(org)) == "sk-or-keep"
    end

    test "clear_ai_key/1 removes key, nonce and resets the version; the rest stays", %{org: org} do
      {:ok, org} =
        Organizations.update_ai_settings(org, %{
          "openrouter_api_key" => "sk-or-gone",
          "openrouter_model" => "acme/model",
          "openrouter_system_prompt" => "Be terse."
        })

      assert {:ok, cleared} = Organizations.clear_ai_key(org)
      saved = Repo.reload!(cleared)

      assert Organizations.get_decrypted_api_key(saved) == nil
      assert saved.encrypted_openrouter_api_key == nil
      assert saved.openrouter_api_key_nonce == nil
      assert saved.openrouter_key_version == 1
      assert saved.openrouter_model == "acme/model"
      assert saved.openrouter_system_prompt == "Be terse."
    end

    test "clear_smtp_password/1 removes the password; the relay settings stay", %{org: org} do
      {:ok, org} = Organizations.update_smtp_settings(org, smtp())
      assert Organizations.smtp_configured?(org)

      assert {:ok, cleared} = Organizations.clear_smtp_password(org)
      saved = Repo.reload!(cleared)

      assert Organizations.get_decrypted_smtp_password(saved) == nil
      assert saved.encrypted_smtp_password == nil
      assert saved.smtp_password_nonce == nil
      assert saved.smtp_key_version == 1
      assert saved.smtp_host == "smtp.example.com"
      assert saved.smtp_from_email == "a@b.co"
      refute Organizations.smtp_configured?(saved)
    end

    test "a stale struct never decrypts a removed or replaced API key", %{org: org} do
      {:ok, stale} =
        Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-old-key"})

      assert Organizations.get_decrypted_api_key(stale) == "sk-or-old-key"

      {:ok, _} = Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-new-key"})
      assert Organizations.get_decrypted_api_key(stale) == "sk-or-new-key"
      assert Organizations.mask_api_key(stale) == "sk-o...-key"

      {:ok, _} = Organizations.clear_ai_key(Repo.reload!(org))
      assert Organizations.get_decrypted_api_key(stale) == nil
      assert Organizations.mask_api_key(stale) == nil
    end

    test "a stale struct never decrypts a removed or replaced SMTP password", %{org: org} do
      {:ok, stale} = Organizations.update_smtp_settings(org, smtp(%{"smtp_password" => "pw-old"}))
      assert Organizations.get_decrypted_smtp_password(stale) == "pw-old"

      {:ok, _} =
        Organizations.update_smtp_settings(org, %{"smtp_password" => "pw-new-abcdefghij"})

      assert Organizations.get_decrypted_smtp_password(stale) == "pw-new-abcdefghij"
      assert Organizations.mask_smtp_password(stale) == "pw-n...ghij"

      {:ok, _} = Organizations.clear_smtp_password(Repo.reload!(org))
      assert Organizations.get_decrypted_smtp_password(stale) == nil
      assert Organizations.mask_smtp_password(stale) == nil
    end

    test "port and e-mail validation", %{org: org} do
      assert {:error, cs} = Organizations.update_smtp_settings(org, smtp(%{"smtp_port" => "0"}))
      assert %{smtp_port: [_]} = errors_on(cs)

      assert {:error, cs} =
               Organizations.update_smtp_settings(org, smtp(%{"smtp_port" => "65536"}))

      assert %{smtp_port: [_]} = errors_on(cs)

      assert {:error, cs} =
               Organizations.update_smtp_settings(org, smtp(%{"smtp_from_email" => "no at sign"}))

      assert %{smtp_from_email: ["must be a valid email"]} = errors_on(cs)
    end
  end

  describe "update_security_settings/2 (2FA enforcement)" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      plain = user_fixture()
      with_totp = user_with_totp_fixture().user
      m_plain = membership_fixture(plain, org)
      m_totp = membership_fixture(with_totp, org)
      %{org: org, owner: owner, m_plain: m_plain, m_totp: m_totp}
    end

    defp deadline(membership), do: Repo.reload!(membership).totp_required_by

    test "turning enforcement on gives members without 2FA a deadline of now + grace days", ctx do
      assert {:ok, org} =
               Organizations.update_security_settings(ctx.org, %{
                 "enforce_2fa" => "true",
                 "enforce_2fa_grace_period_days" => "7"
               })

      assert org.enforce_2fa
      expected = DateTime.add(DateTime.utc_now(), 7 * 86_400, :second)
      assert abs(DateTime.diff(deadline(ctx.m_plain), expected, :second)) < 10
      assert deadline(ctx.m_totp) == nil
      assert deadline(Repo.get_by!(Membership, user_id: ctx.owner.id)) != nil
    end

    test "people who accept an invite under enforcement get a deadline", ctx do
      {:ok, org} = Organizations.update_security_settings(ctx.org, %{"enforce_2fa" => "true"})
      [first, second] = for _ <- 1..2, do: invite_fixture(org, ctx.owner)

      {:ok, %{membership: existing_user}} =
        Organizations.accept_invite(first, user_fixture(%{email: first.email}))

      {:ok, new_user} =
        Estimate.Accounts.register_user_and_accept_invite(
          %{email: second.email, name: "New", password: "a_valid_password!"},
          second
        )

      assert deadline(existing_user)
      assert deadline(Repo.get_by!(Membership, user_id: new_user.id))
    end

    test "an existing deadline is not pushed back by re-enabling", ctx do
      early = DateTime.add(DateTime.utc_now(:second), 3600)

      Repo.update_all(from(m in Membership, where: m.id == ^ctx.m_plain.id),
        set: [totp_required_by: early]
      )

      assert {:ok, _} =
               Organizations.update_security_settings(ctx.org, %{"enforce_2fa" => "true"})

      assert deadline(ctx.m_plain) == early
    end

    test "turning enforcement off clears every deadline", ctx do
      {:ok, org} = Organizations.update_security_settings(ctx.org, %{"enforce_2fa" => "true"})
      assert deadline(ctx.m_plain)

      assert {:ok, org} = Organizations.update_security_settings(org, %{"enforce_2fa" => "false"})
      refute org.enforce_2fa
      assert deadline(ctx.m_plain) == nil

      assert Repo.all(
               from(m in Membership,
                 where: m.organization_id == ^org.id and not is_nil(m.totp_required_by)
               )
             ) == []
    end

    test "changing only the grace period while enforced leaves deadlines alone", ctx do
      {:ok, org} = Organizations.update_security_settings(ctx.org, %{"enforce_2fa" => "true"})
      before = deadline(ctx.m_plain)

      assert {:ok, org} =
               Organizations.update_security_settings(org, %{
                 "enforce_2fa_grace_period_days" => "30"
               })

      assert org.enforce_2fa_grace_period_days == 30
      assert deadline(ctx.m_plain) == before
    end

    test "other organizations' memberships are not touched", ctx do
      %{user: _o2, organization: org2} = user_with_organization_fixture()
      m2 = membership_fixture(user_fixture(), org2)

      {:ok, org} = Organizations.update_security_settings(ctx.org, %{"enforce_2fa" => "true"})
      assert deadline(m2) == nil

      {:ok, _} = Organizations.update_security_settings(org2, %{"enforce_2fa" => "true"})
      {:ok, _} = Organizations.update_security_settings(org, %{"enforce_2fa" => "false"})
      assert deadline(m2)
    end

    test "a member who sets up 2FA loses their own deadlines, nobody else's", ctx do
      %{user: owner2, organization: org2} = user_with_organization_fixture()
      elsewhere = membership_fixture(%{id: ctx.m_plain.user_id}, org2)

      for org <- [ctx.org, org2],
          do: {:ok, _} = Organizations.update_security_settings(org, %{"enforce_2fa" => "true"})

      Organizations.clear_2fa_deadlines_for_user(ctx.m_plain.user_id)

      assert deadline(ctx.m_plain) == nil
      assert deadline(elsewhere) == nil
      assert deadline(Repo.get_by!(Membership, user_id: ctx.owner.id))
      assert deadline(Repo.get_by!(Membership, user_id: owner2.id))
    end

    test "the grace period must be between 1 and 90 days and nothing is written otherwise", ctx do
      for bad <- ["0", "91", "-3"] do
        assert {:error, cs} =
                 Organizations.update_security_settings(ctx.org, %{
                   "enforce_2fa" => "true",
                   "enforce_2fa_grace_period_days" => bad
                 })

        assert %{enforce_2fa_grace_period_days: [_]} = errors_on(cs)
      end

      refute Repo.reload!(ctx.org).enforce_2fa
      assert deadline(ctx.m_plain) == nil
    end
  end

  describe "invites and join requests — failure branches" do
    setup do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      %{inviter: inviter, org: org}
    end

    test "accept_invite refuses an expired invite and creates no membership", %{
      inviter: inviter,
      org: org
    } do
      user = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email})

      past = DateTime.add(DateTime.utc_now(:second), -60)

      {1, _} =
        Repo.update_all(from(i in Invite, where: i.id == ^invite.id), set: [expires_at: past])

      assert {:error, :expired} = Organizations.accept_invite(Repo.reload!(invite), user)
      assert Organizations.get_user_membership(user.id, org.id) == nil
    end

    test "accept_invite for another e-mail or an existing member is refused", %{
      inviter: inviter,
      org: org
    } do
      user = user_fixture()
      stranger = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email})

      assert {:error, :email_mismatch} = Organizations.accept_invite(invite, stranger)

      membership_fixture(user, org)
      assert {:error, :already_member} = Organizations.accept_invite(invite, user)
      assert Repo.reload!(invite).accepted_at == nil
    end

    test "get_valid_invite_by_code/1 trims and upcases, rejects expired and non-binary input", %{
      inviter: inviter,
      org: org
    } do
      {:ok, invite} = Organizations.create_invite_code(org.id, "member", inviter.id)

      assert Organizations.get_valid_invite_by_code("  #{String.downcase(invite.code)} \n").id ==
               invite.id

      assert Organizations.get_valid_invite_by_code("NOSUCHCODE") == nil
      assert Organizations.get_valid_invite_by_code(nil) == nil
      assert Organizations.get_valid_invite_by_code(123) == nil

      past = DateTime.add(DateTime.utc_now(:second), -60)

      {1, _} =
        Repo.update_all(from(i in Invite, where: i.id == ^invite.id), set: [expires_at: past])

      assert Organizations.get_valid_invite_by_code(invite.code) == nil
    end

    test "approve_join_request only works on pending requests", %{inviter: inviter, org: org} do
      user = user_fixture()
      {:ok, request} = Organizations.create_join_request(user.id, org.id)

      assert {:ok, _} = Organizations.approve_join_request(request, inviter.id)
      assert Organizations.get_user_membership(user.id, org.id).role == "member"

      assert {:error, :not_pending} =
               Organizations.approve_join_request(Repo.reload!(request), inviter.id)
    end

    test "approve_join_request for someone who is already a member resolves the request without a second membership",
         %{inviter: inviter, org: org} do
      user = user_fixture()
      {:ok, request} = Organizations.create_join_request(user.id, org.id)
      membership_fixture(user, org, "admin")

      assert {:ok, _} = Organizations.approve_join_request(request, inviter.id)
      assert Repo.reload!(request).status == "approved"
      assert Organizations.get_user_membership(user.id, org.id).role == "admin"
    end

    test "reject_join_request records the reviewer and creates no membership", %{
      inviter: inviter,
      org: org
    } do
      user = user_fixture()
      {:ok, request} = Organizations.create_join_request(user.id, org.id)

      assert {:ok, rejected} = Organizations.reject_join_request(request, inviter.id)
      assert rejected.status == "rejected"
      assert rejected.reviewed_by_id == inviter.id
      assert Organizations.get_user_membership(user.id, org.id) == nil
    end

    test "list_pending_join_requests/1 and get_join_request!/2 are scoped to the organization", %{
      org: org
    } do
      %{organization: other} = user_with_organization_fixture()
      user = user_fixture()
      {:ok, request} = Organizations.create_join_request(user.id, org.id)

      assert [%{id: id}] = Organizations.list_pending_join_requests(org.id)
      assert id == request.id
      assert Organizations.list_pending_join_requests(other.id) == []

      assert_raise Ecto.NoResultsError, fn ->
        Organizations.get_join_request!(request.id, other.id)
      end
    end
  end

  describe "delete_membership/1 (no reassignments)" do
    test "removes a plain member and returns the deleted membership" do
      %{organization: org} = user_with_organization_fixture()
      user = user_fixture()
      membership = membership_fixture(user, org)

      assert {:ok, %Membership{id: id}} = Organizations.delete_membership(membership)
      assert id == membership.id
      assert Organizations.get_user_membership(user.id, org.id) == nil
    end
  end
end
