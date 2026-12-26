defmodule Estimate.Accounts.UserTokenTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.UserToken
  alias Estimate.Repo

  defp age!(token_row_query, seconds) do
    old = DateTime.utc_now() |> DateTime.add(-seconds, :second)
    {1, _} = Repo.update_all(token_row_query, set: [inserted_at: old])
  end

  defp insert_email_token(user, context) do
    {encoded, row} = UserToken.build_email_token(user, context)
    Repo.insert!(row)
    encoded
  end

  defp hashed(encoded) do
    :crypto.hash(:sha256, Base.url_decode64!(encoded, padding: false))
  end

  defp lookup(query), do: Repo.one(query)

  describe "session tokens" do
    test "build_session_token/1 yields a raw 32-byte token stored as-is in the session context" do
      user = user_fixture()

      {token, row} = UserToken.build_session_token(user)

      assert byte_size(token) == 32
      assert row.token == token
      assert row.context == "session"
      assert row.user_id == user.id
      assert is_nil(row.sent_to)
    end

    test "a stored token verifies to its user" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      {:ok, query} = UserToken.verify_session_token_query(token)

      assert lookup(query).id == user.id
    end

    test "a token never issued verifies to nobody" do
      {:ok, query} = UserToken.verify_session_token_query(:crypto.strong_rand_bytes(32))

      assert lookup(query) == nil
    end

    test "valid just inside 60 days, rejected just outside" do
      user = user_fixture()
      fresh = Accounts.generate_user_session_token(user)
      stale = Accounts.generate_user_session_token(user)
      age!(UserToken.by_token_and_context_query(fresh, "session"), 59 * 86_400)
      age!(UserToken.by_token_and_context_query(stale, "session"), 61 * 86_400)

      {:ok, fresh_q} = UserToken.verify_session_token_query(fresh)
      {:ok, stale_q} = UserToken.verify_session_token_query(stale)

      assert lookup(fresh_q).id == user.id
      assert lookup(stale_q) == nil
    end

    test "a session token is not found under another context" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert Repo.one(UserToken.by_token_and_context_query(token, "session"))
      assert Repo.one(UserToken.by_token_and_context_query(token, "confirm")) == nil
    end

    test "each token is independent: deleting one leaves the others" do
      user = user_fixture()
      a = Accounts.generate_user_session_token(user)
      b = Accounts.generate_user_session_token(user)
      refute a == b

      Accounts.delete_user_session_token(a)

      assert Accounts.get_user_by_session_token(a) == nil
      assert Accounts.get_user_by_session_token(b).id == user.id
    end
  end

  describe "hashed e-mail tokens" do
    test "build_email_token/2 returns a url-safe token and stores only its hash" do
      user = user_fixture()

      {encoded, row} = UserToken.build_email_token(user, "confirm")

      assert {:ok, raw} = Base.url_decode64(encoded, padding: false)
      assert byte_size(raw) == 32
      assert row.token == :crypto.hash(:sha256, raw)
      refute row.token == raw
      assert row.context == "confirm"
      assert row.sent_to == user.email
      assert row.user_id == user.id
    end

    for {context, ok_age, bad_age} <- [
          {"confirm", 6 * 86_400, 8 * 86_400},
          {"reset_password", 23 * 3600, 25 * 3600}
        ] do
      test "#{context}: valid inside its window, expired outside" do
        user = user_fixture()
        fresh = insert_email_token(user, unquote(context))
        stale = insert_email_token(user, unquote(context))

        age!(
          UserToken.by_token_and_context_query(hashed(fresh), unquote(context)),
          unquote(ok_age)
        )

        age!(
          UserToken.by_token_and_context_query(hashed(stale), unquote(context)),
          unquote(bad_age)
        )

        {:ok, fresh_q} = UserToken.verify_email_token_query(fresh, unquote(context))
        {:ok, stale_q} = UserToken.verify_email_token_query(stale, unquote(context))

        assert lookup(fresh_q).id == user.id
        assert lookup(stale_q) == nil
      end
    end

    test "a token for one context is refused for another" do
      user = user_fixture()
      confirm = insert_email_token(user, "confirm")

      {:ok, as_reset} = UserToken.verify_email_token_query(confirm, "reset_password")
      {:ok, as_confirm} = UserToken.verify_email_token_query(confirm, "confirm")

      assert lookup(as_reset) == nil
      assert lookup(as_confirm).id == user.id
    end

    test "a token is refused once the user's e-mail changed since it was issued" do
      user = user_fixture()
      token = insert_email_token(user, "reset_password")
      new_email = unique_user_email()

      {1, _} =
        Repo.update_all(from(u in Estimate.Accounts.User, where: u.id == ^user.id),
          set: [email: new_email]
        )

      {:ok, query} = UserToken.verify_email_token_query(token, "reset_password")

      assert lookup(query) == nil
    end

    test "garbage that is not base64 is :error, an unknown valid token finds nobody" do
      assert UserToken.verify_email_token_query("not base64 !!", "confirm") == :error

      unknown = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      {:ok, query} = UserToken.verify_email_token_query(unknown, "confirm")
      assert lookup(query) == nil
    end
  end

  # Nothing in lib/ calls this yet (see the task report); it is a public
  # function with security-relevant windows, so its contract is pinned directly.
  describe "verify_change_email_token_query/2" do
    test "returns the token row inside 1 day for the matching change: context" do
      user = user_fixture()
      encoded = insert_email_token(user, "change:new@example.com")

      {:ok, query} = UserToken.verify_change_email_token_query(encoded, "change:new@example.com")

      row = lookup(query)
      assert row.user_id == user.id
      assert row.context == "change:new@example.com"
    end

    test "expired after a day" do
      user = user_fixture()
      encoded = insert_email_token(user, "change:new@example.com")

      age!(
        UserToken.by_token_and_context_query(hashed(encoded), "change:new@example.com"),
        25 * 3600
      )

      {:ok, query} = UserToken.verify_change_email_token_query(encoded, "change:new@example.com")

      assert lookup(query) == nil
    end

    test "refused for a different change: address" do
      user = user_fixture()
      encoded = insert_email_token(user, "change:new@example.com")

      {:ok, query} =
        UserToken.verify_change_email_token_query(encoded, "change:other@example.com")

      assert lookup(query) == nil
    end

    test "non-base64 input is :error" do
      assert UserToken.verify_change_email_token_query("%%%", "change:a@b.c") == :error
    end
  end

  describe "by_user_and_contexts_query/2" do
    test ":all selects every token of that user and nobody else's" do
      user = user_fixture()
      other = user_fixture()
      Accounts.generate_user_session_token(user)
      insert_email_token(user, "confirm")
      Accounts.generate_user_session_token(other)

      rows = Repo.all(UserToken.by_user_and_contexts_query(user, :all))

      assert length(rows) == 2
      assert Enum.all?(rows, &(&1.user_id == user.id))
    end

    test "a context list narrows to those contexts of that user" do
      user = user_fixture()
      insert_email_token(user_fixture(), "confirm")
      Accounts.generate_user_session_token(user)
      insert_email_token(user, "confirm")
      insert_email_token(user, "reset_password")

      rows = Repo.all(UserToken.by_user_and_contexts_query(user, ["confirm", "reset_password"]))

      assert rows |> Enum.map(& &1.context) |> Enum.sort() == ["confirm", "reset_password"]
    end
  end
end
