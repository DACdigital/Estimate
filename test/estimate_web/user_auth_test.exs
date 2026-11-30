defmodule EstimateWeb.UserAuthTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.UserToken
  alias Estimate.Repo
  alias EstimateWeb.UserAuth

  @password valid_user_password()
  @remember_cookie "_estimate_web_user_remember_me"

  defp bare_conn(session \\ %{}) do
    build_conn() |> Phoenix.ConnTest.init_test_session(session)
  end

  defp login_post(conn, user, extra \\ %{}) do
    post(conn, ~p"/users/log_in", %{
      "user" => Map.merge(%{"email" => user.email, "password" => @password}, extra)
    })
  end

  describe "safe_return_to/1" do
    test "accepts simple local paths" do
      assert UserAuth.safe_return_to("/org/123") == "/org/123"
      assert UserAuth.safe_return_to("/projects/abc/estimations") == "/projects/abc/estimations"
      assert UserAuth.safe_return_to("/org/1?tab=x#frag") == "/org/1?tab=x#frag"
    end

    test "rejects protocol-relative URLs (open redirect)" do
      assert UserAuth.safe_return_to("//evil.com") == nil
      assert UserAuth.safe_return_to("//evil.example") == nil
      assert UserAuth.safe_return_to("/\\evil.com") == nil
      assert UserAuth.safe_return_to("/\\evil.example") == nil
      assert UserAuth.safe_return_to("\\\\evil") == nil
    end

    test "rejects absolute URLs with scheme/host" do
      assert UserAuth.safe_return_to("https://evil.com") == nil
      assert UserAuth.safe_return_to("https://evil.example") == nil
      assert UserAuth.safe_return_to("http://evil.com/path") == nil
    end

    test "rejects paths without a leading slash" do
      assert UserAuth.safe_return_to("evil.com") == nil
      assert UserAuth.safe_return_to("javascript:alert(1)") == nil
    end

    test "rejects non-string input" do
      assert UserAuth.safe_return_to(nil) == nil
      assert UserAuth.safe_return_to(%{}) == nil
    end

    test "accepts ordinary local paths including percent-encoding" do
      for path <- ["/", "/org/abc/projects?x=1#y", "/a%20b", "/a/b?q=a%2Fb"] do
        assert UserAuth.safe_return_to(path) == path
      end
    end

    # Browsers strip tab/CR/LF from URLs before parsing, so "/\n//evil.example" becomes
    # "///evil.example" and leaves the site. Phoenix's redirect(to:) raises on some of
    # these (HTTP 500), so the guard must reject them first.
    test "rejects control characters, whitespace and backslashes anywhere" do
      for path <- [
            "/\n//evil.example",
            "/\t/evil.example",
            "/\r/evil",
            "/ /evil",
            "/a b",
            "/ok\n",
            "/\0x",
            "/\x7Fx",
            "/a b",
            "/a\\b",
            <<"/", 0xFF>>,
            "/\\evil"
          ] do
        assert UserAuth.safe_return_to(path) == nil, "should reject #{inspect(path)}"
      end
    end

    # Browsers do not decode "%09" in a path, but Phoenix's redirect(to:) treats "/%09" as
    # unsafe and raises (HTTP 500). The guard therefore rejects it first, so every value
    # it returns is one Phoenix will redirect to.
    test "rejects \"/%09\" (Phoenix would raise on it) and returns only redirectable values" do
      assert UserAuth.safe_return_to("/%09/evil.example") == nil
      assert UserAuth.safe_return_to("/a/%09/b") == nil

      for path <- ["/", "/a%20b", "/org/abc/projects?x=1#y"] do
        conn = Phoenix.Controller.redirect(Phoenix.ConnTest.build_conn(), to: path)
        assert conn.status == 302
      end
    end
  end

  # The compile-time route check is a runtime-callable hook; calling it makes
  # Phoenix warn about any ~p"..." in the module that no longer matches the router.
  test "every verified route in the module still exists in the router" do
    warnings =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        EstimateWeb.UserAuth.__phoenix_verify_routes__(EstimateWeb.UserAuth)
      end)

    assert warnings == ""
  end

  describe "log_in_user/3 (through POST /users/log_in)" do
    test "issues a stored session token and renews the session", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> Phoenix.ConnTest.init_test_session(%{stale_key: "stale"})
        |> login_post(user)

      token = get_session(conn, :user_token)
      assert Accounts.get_user_by_session_token(token).id == user.id
      assert get_session(conn, :live_socket_id) == "users_sessions:#{Base.url_encode64(token)}"
      refute get_session(conn, :stale_key)
      refute Map.has_key?(conn.resp_cookies, @remember_cookie)
    end

    test "remember_me=true writes a signed, long-lived cookie holding the token", %{conn: conn} do
      user = user_fixture()

      conn = login_post(conn, user, %{"remember_me" => "true"})

      cookie = conn.resp_cookies[@remember_cookie]
      assert cookie.max_age == 60 * 60 * 24 * 60
      assert cookie.same_site == "Lax"
      assert String.starts_with?(cookie.value, "SFMyNTY.")
      assert cookie.value != get_session(conn, :user_token)
    end

    test "remember_me other than \"true\" writes no cookie", %{conn: conn} do
      user = user_fixture()

      conn = login_post(conn, user, %{"remember_me" => "false"})

      assert get_session(conn, :user_token)
      refute Map.has_key?(conn.resp_cookies, @remember_cookie)
    end

    test "redirects to the stored user_return_to, else to the org of the last visit", %{
      conn: conn
    } do
      %{user: user, organization: org} = user_with_organization_fixture()
      {:ok, user} = user |> Ecto.Changeset.change(last_org_id: org.id) |> Repo.update()

      plain = login_post(conn, user)
      assert redirected_to(plain) == ~p"/org/#{org.id}"

      with_return =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{user_return_to: "/account"})
        |> login_post(user)

      assert redirected_to(with_return) == "/account"
    end

    test "log_in_user/2 defaults to no remember-me cookie" do
      user = user_fixture()

      conn = UserAuth.log_in_user(bare_conn(), user)

      assert get_session(conn, :user_token)
      refute Map.has_key?(conn.resp_cookies, @remember_cookie)
      assert redirected_to(conn) == ~p"/organizations"
    end
  end

  describe "fetch_current_user (browser pipeline)" do
    test "a valid session token assigns the user", %{conn: conn} do
      user = user_fixture()

      conn = conn |> log_in_user(user) |> get(~p"/account")

      assert conn.assigns.current_user.id == user.id
    end

    test "no token at all assigns nil and the guarded route refuses", %{conn: conn} do
      conn = get(conn, ~p"/account")

      assert conn.assigns.current_user == nil
      assert redirected_to(conn) == ~p"/users/log_in"
    end

    test "an unknown session token assigns nil", %{conn: conn} do
      conn =
        conn
        |> Phoenix.ConnTest.init_test_session(%{user_token: :crypto.strong_rand_bytes(32)})
        |> get(~p"/account")

      assert conn.assigns.current_user == nil
      assert redirected_to(conn) == ~p"/users/log_in"
    end

    test "a session token older than 60 days is refused", %{conn: conn} do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      old = DateTime.utc_now() |> DateTime.add(-61 * 86_400, :second)

      {1, _} =
        Repo.update_all(UserToken.by_token_and_context_query(token, "session"),
          set: [inserted_at: old]
        )

      conn =
        conn
        |> Phoenix.ConnTest.init_test_session(%{user_token: token})
        |> get(~p"/account")

      assert conn.assigns.current_user == nil
      assert redirected_to(conn) == ~p"/users/log_in"
    end

    test "the remember-me cookie logs the user in and restores the session token", %{conn: conn} do
      user = user_fixture()
      login = login_post(conn, user, %{"remember_me" => "true"})
      signed = login.resp_cookies[@remember_cookie].value
      token = get_session(login, :user_token)

      conn = build_conn() |> put_req_cookie(@remember_cookie, signed) |> get(~p"/account")

      assert conn.assigns.current_user.id == user.id
      assert get_session(conn, :user_token) == token
      assert get_session(conn, :live_socket_id) == "users_sessions:#{Base.url_encode64(token)}"
    end

    test "a tampered remember-me cookie is ignored", %{conn: conn} do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      # Unsigned value: the signed-cookie reader must reject it.
      conn =
        conn |> put_req_cookie(@remember_cookie, Base.url_encode64(token)) |> get(~p"/account")

      assert conn.assigns.current_user == nil
      assert redirected_to(conn) == ~p"/users/log_in"
    end
  end

  describe "require_authenticated_user plug" do
    test "unauthenticated GET: flash, return_to remembered, redirect to log in", %{conn: conn} do
      conn = get(conn, ~p"/account?tab=security")

      assert redirected_to(conn) == ~p"/users/log_in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must log in to access this page."

      assert get_session(conn, :user_return_to) == "/account?tab=security"
    end

    test "unauthenticated non-GET: redirected but nothing remembered", %{conn: conn} do
      conn = delete(conn, ~p"/users/log_out")

      assert redirected_to(conn) == ~p"/users/log_in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must log in to access this page."

      refute get_session(conn, :user_return_to)
    end

    test "authenticated request passes", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get(~p"/account")

      assert html_response(conn, 200)
    end
  end

  describe "redirect_if_user_is_authenticated plug" do
    test "anonymous visitor may see log in", %{conn: conn} do
      assert {:ok, _lv, _html} = live(conn, ~p"/users/log_in")
    end

    test "authenticated user is sent to the app", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get(~p"/users/log_in")

      assert redirected_to(conn) == ~p"/organizations"
    end
  end

  describe "log_out_user/1" do
    test "deletes the session token, broadcasts disconnect, clears cookie and session", %{
      conn: conn
    } do
      user = user_fixture()
      login = login_post(conn, user, %{"remember_me" => "true"})
      token = get_session(login, :user_token)
      live_socket_id = get_session(login, :live_socket_id)
      EstimateWeb.Endpoint.subscribe(live_socket_id)

      conn = login |> recycle() |> delete(~p"/users/log_out")

      assert redirected_to(conn) == ~p"/"
      assert Accounts.get_user_by_session_token(token) == nil
      refute get_session(conn, :user_token)
      assert_receive %Phoenix.Socket.Broadcast{topic: ^live_socket_id, event: "disconnect"}
      assert conn.resp_cookies[@remember_cookie].max_age == 0
    end

    test "the logged-out token no longer authenticates a request", %{conn: conn} do
      user = user_fixture()
      login = login_post(conn, user)
      token = get_session(login, :user_token)
      login |> recycle() |> delete(~p"/users/log_out")

      stale =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{user_token: token})
        |> get(~p"/account")

      assert redirected_to(stale) == ~p"/users/log_in"
    end

    test "without any session token it just resets the session and redirects" do
      conn = UserAuth.log_out_user(bare_conn(%{other: 1}))

      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :other)
    end
  end

  describe "pending 2FA session helpers" do
    test "put_pending_2fa/3 keeps return_to, records user and remember-me, drops the rest" do
      user = user_fixture()

      conn =
        %{user_return_to: "/org/x", leftover: 1}
        |> bare_conn()
        |> UserAuth.put_pending_2fa(user, %{"remember_me" => "true"})

      assert get_session(conn, :pending_2fa_user_id) == user.id
      assert get_session(conn, :user_return_to) == "/org/x"
      assert get_session(conn, :pending_2fa_remember_me) == "true"
      refute get_session(conn, :leftover)
      refute get_session(conn, :user_token)
    end

    test "put_pending_2fa/2 without params records no remember-me" do
      conn = UserAuth.put_pending_2fa(bare_conn(), user_fixture())

      assert get_session(conn, :pending_2fa_remember_me) == nil
    end

    test "get_pending_2fa_user/1 returns the pending user, or nil" do
      user = user_fixture()

      assert UserAuth.get_pending_2fa_user(bare_conn(%{pending_2fa_user_id: user.id})).id ==
               user.id

      assert UserAuth.get_pending_2fa_user(bare_conn()) == nil
    end

    test "clear_pending_2fa/1 removes the pending user and remember-me" do
      conn =
        %{pending_2fa_user_id: "x", pending_2fa_remember_me: "true", keep: 1}
        |> bare_conn()
        |> UserAuth.clear_pending_2fa()

      refute get_session(conn, :pending_2fa_user_id)
      refute get_session(conn, :pending_2fa_remember_me)
      assert get_session(conn, :keep) == 1
    end

    test "pending_2fa_remember_me_params/1 only honours the exact string \"true\"" do
      assert UserAuth.pending_2fa_remember_me_params(
               bare_conn(%{pending_2fa_remember_me: "true"})
             ) ==
               %{"remember_me" => "true"}

      assert UserAuth.pending_2fa_remember_me_params(
               bare_conn(%{pending_2fa_remember_me: "false"})
             ) == %{}

      assert UserAuth.pending_2fa_remember_me_params(bare_conn()) == %{}
    end

    # Not wired into the router (the route uses the on_mount hook), so it is
    # exercised directly.
    test "require_pending_2fa plug lets a pending session through and refuses the rest" do
      allowed = UserAuth.require_pending_2fa(bare_conn(%{pending_2fa_user_id: "u"}), [])
      refute allowed.halted
      refute allowed.status

      denied = UserAuth.require_pending_2fa(bare_conn(), [])
      assert denied.halted
      assert redirected_to(denied) == ~p"/users/log_in"
    end
  end

  describe "on_mount hooks" do
    test ":ensure_authenticated halts a connected mount whose token went stale", %{conn: conn} do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      conn =
        conn
        |> Phoenix.ConnTest.init_test_session(%{user_token: token})
        |> get(~p"/organizations")

      assert html_response(conn, 200)

      # Token revoked between the dead render and the websocket mount.
      Accounts.delete_user_session_token(token)

      result = live(conn)
      assert {:error, {:redirect, %{to: "/users/log_in"}}} = result

      {:ok, followed} = follow_redirect(result, conn)

      assert Phoenix.Flash.get(followed.assigns.flash, :error) ==
               "You must log in to access this page."
    end

    test ":ensure_authenticated lets an authenticated user mount", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())

      assert {:ok, _lv, _html} = live(conn, ~p"/organizations")
    end

    test ":redirect_if_user_is_authenticated redirects a socket that has a user" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      socket = %Phoenix.LiveView.Socket{}

      # Unreachable through a route: the matching plug halts the dead render
      # first, so the hook only ever sees an anonymous session there.
      assert {:halt, halted} =
               UserAuth.on_mount(
                 :redirect_if_user_is_authenticated,
                 %{},
                 %{"user_token" => token},
                 socket
               )

      assert halted.redirected == {:redirect, %{to: ~p"/organizations", status: 302}}
    end

    test ":redirect_if_user_is_authenticated lets an anonymous socket through" do
      assert {:cont, socket} =
               UserAuth.on_mount(
                 :redirect_if_user_is_authenticated,
                 %{},
                 %{},
                 %Phoenix.LiveView.Socket{}
               )

      assert socket.assigns.current_user == nil
    end

    test ":mount_current_user assigns the user or nil, never halts" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert {:cont, with_user} =
               UserAuth.on_mount(
                 :mount_current_user,
                 %{},
                 %{"user_token" => token},
                 %Phoenix.LiveView.Socket{}
               )

      assert with_user.assigns.current_user.id == user.id

      assert {:cont, anon} =
               UserAuth.on_mount(:mount_current_user, %{}, %{}, %Phoenix.LiveView.Socket{})

      assert anon.assigns.current_user == nil
    end

    test ":require_pending_2fa refuses a LiveView mount without a pending session", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/users/two-factor")
    end

    test ":require_pending_2fa assigns the pending user for the two-factor page", %{conn: conn} do
      user = user_fixture()
      conn = Phoenix.ConnTest.init_test_session(conn, %{pending_2fa_user_id: user.id})

      {:ok, lv, _html} = live(conn, ~p"/users/two-factor")

      assert :sys.get_state(lv.pid).socket.assigns.pending_2fa_user.id == user.id
    end
  end
end
