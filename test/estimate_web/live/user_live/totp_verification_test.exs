defmodule EstimateWeb.UserLive.TotpVerificationTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.Totp

  @password valid_user_password()

  # Real pending-2FA state: the password step of an account with TOTP.
  defp pending_conn(conn, user, extra \\ %{}) do
    post(conn, ~p"/users/log_in", %{
      "user" => Map.merge(%{"email" => user.email, "password" => @password}, extra)
    })
  end

  describe "mount" do
    test "without a pending-2FA session it redirects to log in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/users/two-factor")
    end

    test "a fully logged-in user with no pending session is not let in either", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())

      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/users/two-factor")
    end

    test "with a pending session it shows the code form posting to the verify endpoint", %{
      conn: conn
    } do
      %{user: user} = user_with_totp_fixture()
      conn = pending_conn(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/users/two-factor")

      assert has_element?(lv, ~s(#totp_form[action="/users/two-factor/verify"][method="post"]))
      assert has_element?(lv, ~s(#totp_form input[name="code"][maxlength="6"]))
      assert has_element?(lv, ~s(#totp_form input[name="_csrf_token"]))
      assert has_element?(lv, ~s(a[href="/users/log_in"]))
    end

    test "the page does not authenticate: no session token is issued by viewing it", %{conn: conn} do
      %{user: user} = user_with_totp_fixture()
      conn = pending_conn(conn, user)

      conn = get(recycle(conn), ~p"/users/two-factor")

      assert html_response(conn, 200)
      refute get_session(conn, :user_token)
    end
  end

  describe "backup-code toggle" do
    setup %{conn: conn} do
      %{user: user} = user_with_totp_fixture()
      {:ok, lv, _html} = live(pending_conn(conn, user), ~p"/users/two-factor")
      %{lv: lv}
    end

    # Both forms are always rendered (no container changes identity on toggle), so the
    # browser never has to match a skipped submit button against a replaced form.
    test "both forms and both Verify buttons exist in every mode", %{lv: lv} do
      toggle = element(lv, ~s(button[phx-click="toggle_backup"]))

      for _ <- 1..3 do
        assert has_element?(lv, "#totp_form button[type=submit]")
        assert has_element?(lv, "#totp_form_backup button[type=submit]")
        assert has_element?(lv, ~s(#totp_form[phx-update="ignore"]))
        assert has_element?(lv, ~s(#totp_form_backup[phx-update="ignore"]))
        render_click(toggle)
      end
    end

    test "exactly one panel is hidden per mode", %{lv: lv} do
      assert has_element?(lv, "#totp-backup-panel.hidden")
      refute has_element?(lv, "#totp-code-panel.hidden")

      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(lv, "#totp-code-panel.hidden")
      refute has_element?(lv, "#totp-backup-panel.hidden")

      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(lv, "#totp-backup-panel.hidden")
      refute has_element?(lv, "#totp-code-panel.hidden")
    end

    test "each form has its own csrf token, code field, and only the code form autofocuses",
         %{lv: lv} do
      for id <- ["#totp_form", "#totp_form_backup"] do
        assert has_element?(lv, ~s(#{id} input[name="_csrf_token"]))
        assert has_element?(lv, ~s(#{id} input[name="code"]))
      end

      assert has_element?(lv, "#totp_form input[autofocus]")
      refute has_element?(lv, "#totp_form_backup input[autofocus]")
    end

    test "backup mode renders an input that fits an 8-character code; toggling back restores the 6-digit one",
         %{lv: lv} do
      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(lv, ~s(#totp_form_backup input[name="code"][placeholder="Backup code"]))
      refute has_element?(lv, "#totp_form_backup input[maxlength]")
      refute has_element?(lv, "#totp_form_backup input[inputmode]")
      assert has_element?(lv, ~s(#totp_form_backup[action="/users/two-factor/verify"]))

      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(
               lv,
               ~s(#totp_form input[name="code"][maxlength="6"][inputmode="numeric"])
             )
    end

    test "flips the toggle label between the two modes", %{lv: lv} do
      assert has_element?(lv, ~s(button[phx-click="toggle_backup"]), "Use a backup code")

      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(lv, ~s(button[phx-click="toggle_backup"]), "Use authenticator code")

      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      assert has_element?(lv, ~s(button[phx-click="toggle_backup"]), "Use a backup code")
    end
  end

  describe "submitting the form (verify endpoint)" do
    setup %{conn: conn} do
      %{user: user, secret: secret, backup_codes: [backup | _]} = user_with_totp_fixture()
      user = backdate_totp_last_used_at(user)
      %{conn: pending_conn(conn, user), user: user, secret: secret, backup: backup}
    end

    test "a valid authenticator code logs the user in", %{conn: conn, user: user, secret: secret} do
      {:ok, lv, _html} = live(conn, ~p"/users/two-factor")
      assert has_element?(lv, "#totp_form")

      verified = post(conn, ~p"/users/two-factor/verify", %{"code" => valid_totp_code(secret)})

      assert redirected_to(verified) == ~p"/organizations"
      token = get_session(verified, :user_token)
      assert Accounts.get_user_by_session_token(token).id == user.id
      refute get_session(verified, :pending_2fa_user_id)
    end

    test "a wrong code returns to the form and the session stays pending", %{conn: conn} do
      verified = post(conn, ~p"/users/two-factor/verify", %{"code" => "000000"})

      assert redirected_to(verified) == ~p"/users/two-factor"
      refute get_session(verified, :user_token)
      assert get_session(verified, :pending_2fa_user_id)

      {:ok, lv, _html} = live(recycle(verified), ~p"/users/two-factor")
      assert has_element?(lv, "#totp_form")
    end

    test "a backup code posted through the toggled form's own action and field names logs in", %{
      conn: conn,
      user: user,
      backup: backup
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/two-factor")
      lv |> element(~s(button[phx-click="toggle_backup"])) |> render_click()

      form = lv |> element("#totp_form_backup") |> render() |> LazyHTML.from_fragment()
      [action] = form |> LazyHTML.query("form") |> LazyHTML.attribute("action")
      [field] = form |> LazyHTML.query("input[name=code]") |> LazyHTML.attribute("name")
      [csrf] = form |> LazyHTML.query("input[name=_csrf_token]") |> LazyHTML.attribute("value")

      verified = post(conn, action, %{field => backup, "_csrf_token" => csrf})

      token = get_session(verified, :user_token)
      assert Accounts.get_user_by_session_token(token).id == user.id
    end

    test "a backup code logs in once and is then spent", %{conn: conn, user: user, backup: backup} do
      first = post(conn, ~p"/users/two-factor/verify", %{"code" => backup})
      assert get_session(first, :user_token)

      assert length(Totp.get_backup_hashes(Accounts.get_user!(user.id))) == 9

      second =
        build_conn()
        |> pending_conn(user)
        |> post(~p"/users/two-factor/verify", %{"code" => backup})

      refute get_session(second, :user_token)
      assert redirected_to(second) == ~p"/users/two-factor"
    end

    test "an authenticator code already used cannot be replayed", %{
      conn: conn,
      user: user,
      secret: secret
    } do
      code = valid_totp_code(secret)
      assert get_session(post(conn, ~p"/users/two-factor/verify", %{"code" => code}), :user_token)

      replay =
        build_conn()
        |> pending_conn(user)
        |> post(~p"/users/two-factor/verify", %{"code" => code})

      refute get_session(replay, :user_token)
      assert redirected_to(replay) == ~p"/users/two-factor"
    end

    test "a remembered login keeps remember-me through the 2FA step", %{
      user: user,
      secret: secret
    } do
      remembered = pending_conn(build_conn(), user, %{"remember_me" => "true"})
      assert get_session(remembered, :pending_2fa_remember_me) == "true"

      verified =
        post(remembered, ~p"/users/two-factor/verify", %{"code" => valid_totp_code(secret)})

      assert verified.resp_cookies["_estimate_web_user_remember_me"]
    end

    test "without remember-me no cookie is written", %{conn: conn, secret: secret} do
      verified = post(conn, ~p"/users/two-factor/verify", %{"code" => valid_totp_code(secret)})

      assert get_session(verified, :user_token)
      refute Map.has_key?(verified.resp_cookies, "_estimate_web_user_remember_me")
    end
  end
end
