defmodule EstimateWeb.UserLive.AccountSettingsTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.{Totp, User}

  defp name_form(lv, name), do: form(lv, ~s(form[phx-submit="save_name"]), user: %{name: name})

  defp password_form(lv, attrs),
    do: form(lv, ~s(form[phx-submit="save_password"]), password: attrs)

  describe "access" do
    test "a logged-out visitor is sent to the login page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/account")
    end
  end

  describe "profile" do
    setup :register_and_log_in_user

    test "shows the name, the sign-in method and a locked e-mail", %{conn: conn, user: user} do
      {:ok, lv, html} = live(conn, ~p"/account")

      assert html =~ "Email &amp; password"
      assert has_element?(lv, ~s(input[name="user[name]"][value="#{user.name}"]))
      assert has_element?(lv, ~s(input[type="email"][disabled][value="#{user.email}"]))
    end

    test "saving a new name persists it and flashes", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      html = lv |> name_form("Renamed Person") |> render_submit()

      assert html =~ "Name updated"
      assert Accounts.get_user!(user.id).name == "Renamed Person"
      assert has_element?(lv, ~s(input[name="user[name]"][value="Renamed Person"]))
    end

    test "a blank name is refused and the stored name is unchanged", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      html = lv |> name_form("") |> render_submit()

      assert html =~ "can&#39;t be blank"
      refute html =~ "Name updated"
      assert Accounts.get_user!(user.id).name == user.name
    end

    test "an over-long name is refused and live validation reports it before submit",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")
      too_long = String.duplicate("a", 161)

      assert lv |> name_form(too_long) |> render_change() =~ "should be at most 160 character"

      assert lv |> name_form(too_long) |> render_submit() =~ "should be at most 160 character"
      assert Accounts.get_user!(user.id).name == user.name
    end
  end

  describe "password (e-mail & password account)" do
    setup :register_and_log_in_user

    test "the form asks for the current password", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/account")

      assert html =~ "Change Password"
      assert has_element?(lv, ~s(input[name="password[current_password]"]))
    end

    test "a wrong current password is refused and the password is unchanged",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      html =
        lv
        |> password_form(%{
          current_password: "wrong",
          password: "brand_new_password!",
          password_confirmation: "brand_new_password!"
        })
        |> render_submit()

      assert html =~ "is not valid"
      assert User.valid_password?(Accounts.get_user!(user.id), valid_user_password())
    end

    test "a confirmation that does not match is refused", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      attrs = %{
        current_password: valid_user_password(),
        password: "brand_new_password!",
        password_confirmation: "something_else_entirely"
      }

      assert lv |> password_form(attrs) |> render_change() =~ "does not match password"
      assert lv |> password_form(attrs) |> render_submit() =~ "does not match password"
      assert User.valid_password?(Accounts.get_user!(user.id), valid_user_password())
    end

    test "a too-short new password is refused", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      html =
        lv
        |> password_form(%{
          current_password: valid_user_password(),
          password: "short",
          password_confirmation: "short"
        })
        |> render_submit()

      assert html =~ "should be at least"
      assert User.valid_password?(Accounts.get_user!(user.id), valid_user_password())
    end

    test "a valid change stores the new password, ends sessions and goes to login",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      lv
      |> password_form(%{
        current_password: valid_user_password(),
        password: "brand_new_password!",
        password_confirmation: "brand_new_password!"
      })
      |> render_submit()

      flash = assert_redirect(lv, ~p"/users/log_in")
      assert flash["info"] =~ "Password updated"

      updated = Accounts.get_user!(user.id)
      assert User.valid_password?(updated, "brand_new_password!")
      refute User.valid_password?(updated, valid_user_password())
    end

    test "the acting tab leaves with a full redirect that keeps its flash; its own and the other session get a disconnect",
         %{conn: conn, user: user} do
      acting = Plug.Conn.get_session(conn, :user_token)
      other = Accounts.generate_user_session_token(user)
      acting_topic = Accounts.UserToken.live_socket_id(acting)
      other_topic = Accounts.UserToken.live_socket_id(other)
      EstimateWeb.Endpoint.subscribe(acting_topic)
      EstimateWeb.Endpoint.subscribe(other_topic)

      {:ok, lv, _} = live(conn, ~p"/account")
      ref = Process.monitor(lv.pid)

      result =
        lv
        |> password_form(%{
          current_password: valid_user_password(),
          password: "brand_new_password!",
          password_confirmation: "brand_new_password!"
        })
        |> render_submit()

      # a full-page redirect, not a live navigation: no socket is needed to land
      assert {:error, {:redirect, %{to: "/users/log_in", flash: _}}} = result

      {:ok, login_conn} = follow_redirect(result, conn)
      assert html_response(login_conn, 200) =~ "Password updated — please sign in again"

      # the acting session's disconnect comes only after its LiveView has exited
      assert_receive {:DOWN, ^ref, :process, _, _}
      assert_receive %Phoenix.Socket.Broadcast{topic: ^acting_topic, event: "disconnect"}
      assert_receive %Phoenix.Socket.Broadcast{topic: ^other_topic, event: "disconnect"}
      assert Accounts.get_user_by_session_token(acting) == nil
    end
  end

  describe "password (Google account without a password)" do
    setup %{conn: conn} do
      {:ok, user} =
        Accounts.find_or_create_oauth_user(%{email: unique_user_email(), name: "Google Person"})

      %{conn: log_in_user(conn, user), user: user}
    end

    test "offers Set Password without a current-password field", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/account")

      assert html =~ "Signed in with Google"
      assert html =~ "Set Password"
      refute has_element?(lv, ~s(input[name="password[current_password]"]))
    end

    test "setting a password stores it and goes to login", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")
      assert is_nil(Accounts.get_user!(user.id).hashed_password)

      lv
      |> password_form(%{
        password: "my_first_password!",
        password_confirmation: "my_first_password!"
      })
      |> render_submit()

      assert_redirect(lv, ~p"/users/log_in")
      assert User.valid_password?(Accounts.get_user!(user.id), "my_first_password!")
    end

    test "a mismatching confirmation is refused and no password is stored",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account")

      html =
        lv
        |> password_form(%{password: "my_first_password!", password_confirmation: "different!!"})
        |> render_submit()

      assert html =~ "does not match password"
      assert is_nil(Accounts.get_user!(user.id).hashed_password)
    end
  end

  describe "two-factor card" do
    test "a user without 2FA is offered setup and no disable controls", %{conn: conn} do
      {:ok, lv, html} = live(log_in_user(conn, user_fixture()), ~p"/account")

      assert html =~ "Not enabled"
      assert has_element?(lv, ~s(a[href="/account/two-factor/setup"]), "Enable two-factor")
      refute has_element?(lv, ~s(button[phx-click="show_disable_form"]))
    end

    test "an enrolled user sees Enabled, a regenerate link and can open and cancel the disable form",
         %{conn: conn} do
      %{user: user} = user_with_totp_fixture()
      {:ok, lv, html} = live(log_in_user(conn, user), ~p"/account")

      assert html =~ "Enabled"
      assert has_element?(lv, ~s(a[href="/account/two-factor/setup"]), "Regenerate backup codes")
      refute has_element?(lv, ~s(form[phx-submit="disable_totp"]))

      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()
      assert has_element?(lv, ~s(form[phx-submit="disable_totp"]))

      lv |> element(~s(button[phx-click="hide_disable_form"])) |> render_click()
      refute has_element?(lv, ~s(form[phx-submit="disable_totp"]))
      assert User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "a backup code disables 2FA and is not needed afterwards", %{conn: conn} do
      %{user: user, backup_codes: [code | _]} = user_with_totp_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      html =
        lv |> form(~s(form[phx-submit="disable_totp"]), %{"code" => code}) |> render_submit()

      assert html =~ "Two-factor authentication disabled"
      refute has_element?(lv, ~s(form[phx-submit="disable_totp"]))
      assert has_element?(lv, ~s(a[href="/account/two-factor/setup"]), "Enable two-factor")
      updated = Accounts.get_user!(user.id)
      refute User.totp_enabled?(updated)
      assert is_nil(updated.totp_backup_codes)
    end

    test "a backup code disables 2FA even when the stored secret cannot be decrypted", %{
      conn: conn
    } do
      %{user: user, backup_codes: [code | _]} = user_with_totp_fixture()
      user = corrupt_totp_secret(user)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      html =
        ExUnit.CaptureLog.with_log(fn ->
          lv |> form(~s(form[phx-submit="disable_totp"]), %{"code" => code}) |> render_submit()
        end)
        |> elem(0)

      assert html =~ "Two-factor authentication disabled"
      refute User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "a blank or unknown code is refused and 2FA stays on", %{conn: conn} do
      %{user: user} = user_with_totp_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      for bad <- ["", "   ", "zzzzzzzz"] do
        html =
          lv |> form(~s(form[phx-submit="disable_totp"]), %{"code" => bad}) |> render_submit()

        assert html =~ "Invalid code"
      end

      assert User.totp_enabled?(Accounts.get_user!(user.id))
      assert length(Totp.get_backup_hashes(Accounts.get_user!(user.id))) == 10
    end

    defp login_with_code(user, code) do
      conn =
        post(build_conn(), ~p"/users/log_in", %{
          "user" => %{"email" => user.email, "password" => valid_user_password()}
        })

      post(conn, ~p"/users/two-factor/verify", %{"code" => code})
    end

    defp submit_disable(lv, code),
      do: lv |> form(~s(form[phx-submit="disable_totp"]), %{"code" => code}) |> render_submit()

    test "a backup code spent at login after the page was mounted is refused", %{conn: conn} do
      %{user: user, backup_codes: [code | _]} = user_with_totp_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      assert get_session(login_with_code(user, code), :user_token)

      assert submit_disable(lv, code) =~ "Invalid code"
      assert User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "a TOTP code used at login after the page was mounted cannot be replayed", %{conn: conn} do
      %{user: user, secret: secret} = user_with_totp_fixture()
      user = backdate_totp_last_used_at(user)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      code = valid_totp_code(secret)
      assert get_session(login_with_code(user, code), :user_token)

      assert submit_disable(lv, code) =~ "Invalid code"
      assert User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "after 5 wrong codes even a correct one is refused with the too-many-attempts flash",
         %{conn: conn} do
      %{user: user, secret: secret} = user_with_totp_fixture()
      user = backdate_totp_last_used_at(user)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      for _ <- 1..5, do: assert(submit_disable(lv, "000000") =~ "Invalid code")

      html = submit_disable(lv, valid_totp_code(secret))

      assert html =~ "Too many attempts. Please try again later."
      assert User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "a correct code within the limit disables 2FA and resets the counter", %{conn: conn} do
      %{user: user, secret: secret} = user_with_totp_fixture()
      user = backdate_totp_last_used_at(user)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      for _ <- 1..4, do: assert(submit_disable(lv, "000000") =~ "Invalid code")
      assert submit_disable(lv, valid_totp_code(secret)) =~ "Two-factor authentication disabled"

      refute User.totp_enabled?(Accounts.get_user!(user.id))
      assert {:allow, 1} = Estimate.RateLimit.check(:totp_attempt, user.id)
    end

    test "a code with surrounding spaces is accepted (trimmed)", %{conn: conn} do
      %{user: user, secret: secret} = user_with_totp_fixture()
      user = backdate_totp_last_used_at(user)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account")
      lv |> element(~s(button[phx-click="show_disable_form"])) |> render_click()

      lv
      |> form(~s(form[phx-submit="disable_totp"]), %{"code" => " #{valid_totp_code(secret)} "})
      |> render_submit()

      refute User.totp_enabled?(Accounts.get_user!(user.id))
    end
  end
end
