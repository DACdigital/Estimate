defmodule EstimateWeb.GoogleAuthControllerTest do
  use EstimateWeb.ConnCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.User
  alias Estimate.Repo
  alias Estimate.TestSupport.GoogleStrategyStub, as: Stub

  # The stub reads/writes the test process dictionary; the controller runs in
  # this same process under ConnCase.

  defp google_profile(overrides \\ %{}) do
    Map.merge(
      %{"email" => unique_user_email(), "email_verified" => true, "name" => "Gina Google"},
      overrides
    )
  end

  defp stage_callback(profile), do: Stub.stub_callback({:ok, %{user: profile, token: %{}}})

  defp user_count, do: Repo.aggregate(User, :count)

  defp session_conn(conn, session \\ %{}) do
    Phoenix.ConnTest.init_test_session(
      conn,
      Map.merge(%{google_session_params: %{"s" => "1"}}, session)
    )
  end

  describe "GET /auth/google (request)" do
    test "redirects to the provider URL and stores the session params", %{conn: conn} do
      Stub.stub_authorize_url(
        {:ok, %{url: "https://accounts.example/auth?x=1", session_params: %{"state" => "abc"}}}
      )

      conn = get(conn, ~p"/auth/google")

      assert redirected_to(conn) == "https://accounts.example/auth?x=1"
      assert get_session(conn, :google_session_params) == %{"state" => "abc"}
      refute get_session(conn, :user_return_to)
    end

    test "hands the strategy the configured client and the callback URL", %{conn: conn} do
      Stub.stub_authorize_url({:ok, %{url: "https://accounts.example/a", session_params: %{}}})

      get(conn, ~p"/auth/google")

      config = Process.get(:google_stub_last_authorize_config)
      assert config[:client_id] == "test-client-id"
      assert config[:client_secret] == "test-client-secret"
      assert config[:redirect_uri] == url(~p"/auth/google/callback")
    end

    test "stores a safe return_to in the session", %{conn: conn} do
      Stub.stub_authorize_url({:ok, %{url: "https://accounts.example/a", session_params: %{}}})

      conn = get(conn, ~p"/auth/google", %{"return_to" => "/org/abc/projects"})

      assert get_session(conn, :user_return_to) == "/org/abc/projects"
    end

    for bad <- ["https://evil.example/x", "//evil.example", "/\\evil.example", "evil"] do
      test "does NOT store the unsafe return_to #{inspect(bad)}", %{conn: conn} do
        Stub.stub_authorize_url({:ok, %{url: "https://accounts.example/a", session_params: %{}}})

        conn = get(conn, ~p"/auth/google", %{"return_to" => unquote(bad)})

        assert redirected_to(conn) == "https://accounts.example/a"
        refute get_session(conn, :user_return_to)
      end
    end

    test "a strategy error flashes and sends the user back to log in", %{conn: conn} do
      Stub.stub_authorize_url({:error, :boom})

      conn = get(conn, ~p"/auth/google")

      assert redirected_to(conn) == ~p"/users/log_in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Failed to start Google authentication"

      refute get_session(conn, :google_session_params)
    end

    test "an already logged-in user is bounced without contacting the strategy", %{conn: conn} do
      user = user_fixture()

      conn = conn |> log_in_user(user) |> get(~p"/auth/google")

      assert redirected_to(conn) == ~p"/organizations"
      assert Process.get(:google_stub_last_authorize_config) == nil
      refute get_session(conn, :google_session_params)
    end

    test "a logged-in user with a last org is bounced to that org", %{conn: conn} do
      %{user: user, organization: org} = user_with_organization_fixture()
      {:ok, user} = user |> Ecto.Changeset.change(last_org_id: org.id) |> Repo.update()

      conn = conn |> log_in_user(user) |> get(~p"/auth/google")

      assert redirected_to(conn) == ~p"/org/#{org.id}"
    end
  end

  describe "GET /auth/google/callback" do
    test "verified e-mail, new user: account created (confirmed) and logged in", %{conn: conn} do
      profile = google_profile()
      stage_callback(profile)
      before = user_count()

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert user_count() == before + 1
      user = Accounts.get_user_by_email(profile["email"])
      assert user.name == "Gina Google"
      assert user.confirmed_at
      assert is_nil(user.hashed_password)

      assert redirected_to(conn) == ~p"/organizations"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Welcome back!"
      assert Accounts.get_user_by_session_token(get_session(conn, :user_token)).id == user.id
      refute get_session(conn, :google_session_params)
    end

    test "passes the stored session params and the callback params to the strategy", %{
      conn: conn
    } do
      stage_callback(google_profile())

      conn
      |> session_conn(%{google_session_params: %{"state" => "st"}})
      |> get(~p"/auth/google/callback", %{"code" => "the-code", "state" => "st"})

      {config, params} = Stub.last_callback_call()
      assert config[:session_params] == %{"state" => "st"}
      assert config[:client_id] == "test-client-id"
      assert params == %{"code" => "the-code", "state" => "st"}
    end

    test "a missing Google name falls back to the e-mail address", %{conn: conn} do
      profile = google_profile() |> Map.delete("name")
      stage_callback(profile)

      conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert Accounts.get_user_by_email(profile["email"]).name == profile["email"]
    end

    test "existing user: logged in, no second account, name untouched", %{conn: conn} do
      existing = user_fixture(%{name: "Original Name"})
      stage_callback(google_profile(%{"email" => existing.email, "name" => "Other"}))
      before = user_count()

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert user_count() == before
      assert Accounts.get_user_by_session_token(get_session(conn, :user_token)).id == existing.id
      assert Accounts.get_user!(existing.id).name == "Original Name"
      assert redirected_to(conn) == ~p"/organizations"
      refute get_session(conn, :google_session_params)
    end

    test "login honours a stored return_to", %{conn: conn} do
      stage_callback(google_profile())

      conn =
        conn
        |> session_conn(%{user_return_to: "/org/xyz/projects"})
        |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == "/org/xyz/projects"
      assert get_session(conn, :user_token)
    end

    test "user with TOTP enabled: pending 2FA, NOT logged in", %{conn: conn} do
      %{user: user} = user_with_totp_fixture()
      stage_callback(google_profile(%{"email" => user.email}))

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/users/two-factor"
      refute get_session(conn, :user_token)
      assert get_session(conn, :pending_2fa_user_id) == user.id
      refute get_session(conn, :google_session_params)
    end

    test "email_verified false: refused, no user created, no session", %{conn: conn} do
      profile = google_profile(%{"email_verified" => false})
      stage_callback(profile)
      before = user_count()

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/users/log_in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Google account email is not verified"

      assert user_count() == before
      assert is_nil(Accounts.get_user_by_email(profile["email"]))
      refute get_session(conn, :user_token)
      refute get_session(conn, :google_session_params)
    end

    test "email_verified absent: refused", %{conn: conn} do
      profile = google_profile() |> Map.delete("email_verified")
      stage_callback(profile)

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/users/log_in"
      assert is_nil(Accounts.get_user_by_email(profile["email"]))
      refute get_session(conn, :user_token)
    end

    # Only the boolean true is trusted; truthy lookalikes are not.
    for {label, value} <- [string_false: "false", string_true: "true", integer_one: 1, nil: nil] do
      test "email_verified #{label} (#{inspect(value)}): refused, no user, no session", %{
        conn: conn
      } do
        profile = google_profile(%{"email_verified" => unquote(value)})
        stage_callback(profile)
        before = user_count()

        conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

        assert redirected_to(conn) == ~p"/users/log_in"
        assert user_count() == before
        assert is_nil(Accounts.get_user_by_email(profile["email"]))
        refute get_session(conn, :user_token)
      end
    end

    test "unverified Google e-mail of an EXISTING user does not log them in", %{conn: conn} do
      existing = user_fixture()
      stage_callback(google_profile(%{"email" => existing.email, "email_verified" => false}))

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/users/log_in"
      refute get_session(conn, :user_token)
      refute get_session(conn, :pending_2fa_user_id)
    end

    test "strategy error: refused, no user, no session", %{conn: conn} do
      Stub.stub_callback({:error, :invalid_state})
      before = user_count()

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"error" => "denied"})

      assert redirected_to(conn) == ~p"/users/log_in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Google authentication failed"
      assert user_count() == before
      refute get_session(conn, :user_token)
      refute get_session(conn, :google_session_params)
    end

    test "account creation failure: refused, no session", %{conn: conn} do
      stage_callback(google_profile(%{"email" => "not an email"}))
      before = user_count()

      conn = conn |> session_conn() |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/users/log_in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Failed to create account"
      assert user_count() == before
      refute get_session(conn, :user_token)
      refute get_session(conn, :google_session_params)
    end

    test "an already logged-in user is bounced without calling the strategy", %{conn: conn} do
      user = user_fixture()
      stage_callback(google_profile())

      conn = conn |> log_in_user(user) |> get(~p"/auth/google/callback", %{"code" => "c"})

      assert redirected_to(conn) == ~p"/organizations"
      assert Stub.last_callback_call() == nil
    end
  end
end
