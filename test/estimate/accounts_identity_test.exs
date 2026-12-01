defmodule Estimate.AccountsIdentityTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.{Organization, User, UserToken}
  alias Estimate.Organizations
  alias Estimate.Organizations.Currencies

  describe "organization seeding" do
    test "create_organization_with_owner/2 seeds currencies and templates and makes the user owner" do
      user = user_fixture()

      assert {:ok, %Organization{} = org} =
               Accounts.create_organization_with_owner(%{name: "Fresh Org"}, user.id)

      assert Organizations.get_user_membership(user.id, org.id).role == "owner"
      assert Currencies.list_currencies(org.id) |> length() == 4
      assert Accounts.list_role_templates(org.id) |> length() == 8
    end

    test "seed_default_role_templates/1 on an org without a main currency creates templates but no rates" do
      org = organization_fixture()
      assert Currencies.get_main_currency(org.id) == nil

      assert :ok = Accounts.seed_default_role_templates(org.id)

      templates = Accounts.list_role_templates(org.id)
      assert length(templates) == 8
      assert Enum.all?(templates, &(&1.rates == []))
    end
  end

  describe "find_or_create_oauth_user/1" do
    test "creates a confirmed user without a password for a new e-mail" do
      email = unique_user_email()

      assert {:ok, %User{} = user} =
               Accounts.find_or_create_oauth_user(%{email: email, name: "G User"})

      assert user.email == email
      assert user.confirmed_at
      assert user.hashed_password == nil
      assert Accounts.get_user_by_email(email).id == user.id
    end

    test "returns the existing user, whatever name the provider sends, without a second row" do
      existing = user_fixture()

      assert {:ok, found} =
               Accounts.find_or_create_oauth_user(%{email: existing.email, name: "Other Name"})

      assert found.id == existing.id
      assert found.name == existing.name
      assert Repo.aggregate(from(u in User, where: u.email == ^existing.email), :count) == 1
    end

    test "an invalid new e-mail or missing name is an error changeset" do
      assert {:error, cs} = Accounts.find_or_create_oauth_user(%{email: "no-at-sign", name: "X"})
      assert %{email: [_]} = errors_on(cs)

      assert {:error, cs} =
               Accounts.find_or_create_oauth_user(%{email: unique_user_email(), name: ""})

      assert %{name: ["can't be blank"]} = errors_on(cs)
    end
  end

  describe "register_user/1 and change_user_registration/2" do
    test "register_user stores a hashed password, never the plain one" do
      attrs = valid_user_attributes()
      assert {:ok, user} = Accounts.register_user(attrs)
      assert is_binary(user.hashed_password)
      refute user.hashed_password == attrs.password
      assert Accounts.get_user_by_email_and_password(attrs.email, attrs.password).id == user.id
      refute Accounts.get_user_by_email_and_password(attrs.email, "wrong-password!")
    end

    test "register_user rejects a duplicate e-mail" do
      user = user_fixture()
      assert {:error, cs} = Accounts.register_user(valid_user_attributes(%{email: user.email}))
      assert %{email: ["has already been taken"]} = errors_on(cs)
    end

    test "change_user_registration does not hash or hit the database" do
      cs =
        Accounts.change_user_registration(%User{}, %{
          email: "a@b.co",
          password: "hello_world!",
          name: "N"
        })

      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :password) == "hello_world!"
      assert Ecto.Changeset.get_change(cs, :hashed_password) == nil
    end
  end

  describe "touch_user_activity/2" do
    setup do
      %{user: user, organization: org} = user_with_organization_fixture()
      %{user: user, org: org}
    end

    test "a different org updates last_org_id and last_active_at", %{user: user, org: org} do
      assert {:ok, updated} = Accounts.touch_user_activity(user, org.id)
      assert updated.last_org_id == org.id
      assert %DateTime{} = updated.last_active_at
      assert Accounts.get_user!(user.id).last_org_id == org.id
    end

    test "the same org with no recorded activity records it", %{user: user, org: org} do
      {:ok, user} = Accounts.touch_user_activity(user, org.id)

      {1, _} =
        Repo.update_all(from(u in User, where: u.id == ^user.id), set: [last_active_at: nil])

      assert {:ok, updated} = Accounts.touch_user_activity(Repo.reload!(user), org.id)
      assert %DateTime{} = updated.last_active_at
    end

    test "the same org with stale activity (>= 15 min) refreshes it", %{user: user, org: org} do
      {:ok, user} = Accounts.touch_user_activity(user, org.id)
      stale = DateTime.add(DateTime.utc_now(:second), -16 * 60)

      {1, _} =
        Repo.update_all(from(u in User, where: u.id == ^user.id), set: [last_active_at: stale])

      assert {:ok, updated} = Accounts.touch_user_activity(Repo.reload!(user), org.id)
      assert DateTime.diff(updated.last_active_at, stale, :minute) >= 15
      assert DateTime.diff(Accounts.get_user!(user.id).last_active_at, stale, :minute) >= 15
    end

    test "the same org with recent activity writes nothing", %{user: user, org: org} do
      {:ok, user} = Accounts.touch_user_activity(user, org.id)
      recent = DateTime.add(DateTime.utc_now(:second), -5 * 60)

      {1, _} =
        Repo.update_all(from(u in User, where: u.id == ^user.id), set: [last_active_at: recent])

      assert Accounts.touch_user_activity(Repo.reload!(user), org.id) == :ok
      assert Accounts.get_user!(user.id).last_active_at == recent
    end
  end

  describe "confirmation" do
    test "deliver_user_confirmation_instructions/2 refuses an already confirmed user" do
      user = user_fixture() |> Accounts.User.confirm_changeset() |> Repo.update!()

      assert Accounts.deliver_user_confirmation_instructions(user, &"/c/#{&1}") ==
               {:error, :already_confirmed}
    end

    test "a delivered token confirms the user once, then is spent" do
      user = user_fixture()
      refute user.confirmed_at

      assert {:ok, token} = Accounts.deliver_user_confirmation_instructions(user, &"/c/#{&1}")
      assert Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      assert {:ok, confirmed} = Accounts.confirm_user(token)
      assert confirmed.id == user.id
      assert confirmed.confirmed_at
      assert Accounts.get_user!(user.id).confirmed_at
      refute Repo.get_by(UserToken, user_id: user.id, context: "confirm")

      assert Accounts.confirm_user(token) == :error
    end

    test "an unknown or malformed token is :error" do
      assert Accounts.confirm_user("not-a-token") == :error

      assert Accounts.confirm_user(
               Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
             ) == :error
    end
  end

  describe "email change (context functions)" do
    test "apply_user_email returns the user with the new e-mail without persisting it" do
      user = user_fixture()
      new_email = unique_user_email()

      assert {:ok, applied} =
               Accounts.apply_user_email(user, valid_user_password(), %{email: new_email})

      assert applied.email == new_email
      assert Accounts.get_user!(user.id).email == user.email
    end

    test "apply_user_email checks the current password" do
      user = user_fixture()

      assert {:error, cs} =
               Accounts.apply_user_email(user, "wrong-password!", %{email: unique_user_email()})

      assert %{current_password: ["is not valid"]} = errors_on(cs)
    end

    test "apply_user_email rejects an unchanged or taken e-mail" do
      user = user_fixture()
      other = user_fixture()

      assert {:error, cs} =
               Accounts.apply_user_email(user, valid_user_password(), %{email: user.email})

      assert %{email: ["did not change"]} = errors_on(cs)

      assert {:error, cs} =
               Accounts.apply_user_email(user, valid_user_password(), %{email: other.email})

      assert %{email: ["has already been taken"]} = errors_on(cs)
    end

    test "change_user_email with no attrs is an unchanged, valid-so-far changeset" do
      user = user_fixture()
      cs = Accounts.change_user_email(user)
      assert cs.changes == %{}
      assert errors_on(cs) == %{email: ["did not change"]}
    end

    test "change_user_email builds a changeset without validating uniqueness" do
      user = user_fixture()
      other = user_fixture()
      cs = Accounts.change_user_email(user, %{email: other.email})
      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :email) == other.email
    end
  end

  describe "password and name" do
    test "set_user_password sets the password without a current-password check and drops sessions" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert {:ok, updated} =
               Accounts.set_user_password(user, %{
                 password: "brand_new_pass!",
                 password_confirmation: "brand_new_pass!"
               })

      assert Accounts.get_user_by_email_and_password(user.email, "brand_new_pass!").id ==
               updated.id

      assert Accounts.get_user_by_session_token(token) == nil
    end

    test "set_user_password rejects a mismatched confirmation and keeps the old password" do
      user = user_fixture()

      assert {:error, cs} =
               Accounts.set_user_password(user, %{
                 password: "brand_new_pass!",
                 password_confirmation: "different"
               })

      assert %{password_confirmation: ["does not match password"]} = errors_on(cs)
      assert Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end

    test "update_user_name persists, a blank name is rejected" do
      user = user_fixture()
      assert {:ok, updated} = Accounts.update_user_name(user, %{name: "New Name"})
      assert Accounts.get_user!(user.id).name == "New Name"
      assert updated.name == "New Name"

      assert {:error, cs} = Accounts.update_user_name(user, %{name: ""})
      assert %{name: ["can't be blank"]} = errors_on(cs)
      assert Accounts.change_user_name(user, %{name: "X"}).changes == %{name: "X"}
    end

    test "reset_user_password with a token user changes the password and drops every token" do
      user = user_fixture()
      session = Accounts.generate_user_session_token(user)
      {:ok, reset} = Accounts.deliver_user_reset_password_instructions(user, &"/r/#{&1}")
      assert Accounts.get_user_by_reset_password_token(reset).id == user.id

      assert {:ok, _} =
               Accounts.reset_user_password(user, %{
                 password: "another_pass_1!",
                 password_confirmation: "another_pass_1!"
               })

      assert Accounts.get_user_by_session_token(session) == nil
      assert Accounts.get_user_by_reset_password_token(reset) == nil
      assert Accounts.get_user_by_email_and_password(user.email, "another_pass_1!")
    end
  end

  describe "sessions" do
    test "generate / lookup / delete" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert Accounts.get_user_by_session_token(token).id == user.id
      assert Accounts.delete_user_session_token(token) == :ok
      assert Accounts.get_user_by_session_token(token) == nil
    end
  end

  describe "get_user_by_email/1" do
    test "finds an exact e-mail, nothing for an unknown one" do
      user = user_fixture()
      assert Accounts.get_user_by_email(user.email).id == user.id
      assert Accounts.get_user_by_email("nobody@example.com") == nil
    end
  end

  describe "a password change closes the user's open LiveViews" do
    @new_password %{password: "brand_new_pass!", password_confirmation: "brand_new_pass!"}

    defp socket_topic(token), do: "users_sessions:" <> Base.url_encode64(token)

    defp sessions_with_watchers do
      user = user_fixture()
      other = user_fixture()

      tokens = for u <- [user, user, other], do: Accounts.generate_user_session_token(u)
      Enum.each(tokens, &EstimateWeb.Endpoint.subscribe(socket_topic(&1)))
      {user, tokens}
    end

    defp assert_disconnected(token) do
      topic = socket_topic(token)
      assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
    end

    defp refute_disconnected(token) do
      topic = socket_topic(token)
      refute_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
    end

    test "update_user_password disconnects every session of the user, not another user's" do
      {user, [a, b, other_token]} = sessions_with_watchers()

      assert {:ok, _} =
               Accounts.update_user_password(
                 user,
                 valid_user_password(),
                 Map.put(@new_password, :current_password, valid_user_password())
               )

      assert_disconnected(a)
      assert_disconnected(b)
      refute_disconnected(other_token)
    end

    test "set_user_password disconnects every session of the user" do
      {user, [a, b, other_token]} = sessions_with_watchers()
      assert {:ok, _} = Accounts.set_user_password(user, @new_password)
      assert_disconnected(a)
      assert_disconnected(b)
      refute_disconnected(other_token)
    end

    test "reset_user_password disconnects every session of the user" do
      {user, [a, b, other_token]} = sessions_with_watchers()
      assert {:ok, _} = Accounts.reset_user_password(user, @new_password)
      assert_disconnected(a)
      assert_disconnected(b)
      refute_disconnected(other_token)
    end

    test "except_session: the excepted session gets nothing from the context call, the others do; its token is still deleted" do
      {user, [acting, b, other_token]} = sessions_with_watchers()

      assert {:ok, _} =
               Accounts.update_user_password(
                 user,
                 valid_user_password(),
                 @new_password,
                 except_session: acting
               )

      refute_disconnected(acting)
      assert_disconnected(b)
      refute_disconnected(other_token)
      assert Accounts.get_user_by_session_token(acting) == nil

      # the caller closes the acting session itself afterwards
      assert :ok = Accounts.disconnect_session(acting)
      assert_disconnected(acting)
    end

    test "except_session also applies to set_user_password" do
      {user, [acting, b, _other]} = sessions_with_watchers()
      assert {:ok, _} = Accounts.set_user_password(user, @new_password, except_session: acting)
      refute_disconnected(acting)
      assert_disconnected(b)
      assert Accounts.get_user_by_session_token(acting) == nil
    end

    test "without except_session every session is disconnected and every token deleted" do
      {user, [a, b, _other]} = sessions_with_watchers()
      assert {:ok, _} = Accounts.set_user_password(user, @new_password)
      assert_disconnected(a)
      assert_disconnected(b)
      assert Accounts.get_user_by_session_token(a) == nil
      assert Accounts.get_user_by_session_token(b) == nil
    end

    test "a rejected password change disconnects nobody" do
      {user, [a, b, _other]} = sessions_with_watchers()

      assert {:error, _} =
               Accounts.set_user_password(user, %{password: "x", password_confirmation: "y"})

      refute_disconnected(a)
      refute_disconnected(b)
    end
  end
end
