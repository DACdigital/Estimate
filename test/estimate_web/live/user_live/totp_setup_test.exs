defmodule EstimateWeb.UserLive.TotpSetupTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.{Totp, User}

  defp secret(lv), do: :sys.get_state(lv.pid).socket.assigns.secret
  defp verify_form(lv, code), do: form(lv, ~s(form[phx-submit="verify_code"]), %{"code" => code})
  defp next(lv), do: lv |> element(~s(button[phx-click="next_to_verify"])) |> render_click()

  defp enrol(lv) do
    next(lv)
    lv |> verify_form(valid_totp_code(secret(lv))) |> render_submit()
  end

  describe "access" do
    test "a logged-out visitor is sent to the login page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log_in"}}} =
               live(conn, ~p"/account/two-factor/setup")
    end
  end

  describe "step 1: QR" do
    setup :register_and_log_in_user

    test "shows the QR code and a manual key that is the base32 of the secret",
         %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/account/two-factor/setup")

      assert html =~ "Step 1 of 3"
      assert html =~ "<svg"
      assert render(lv) =~ Base.encode32(secret(lv), padding: false)
      refute has_element?(lv, ~s(form[phx-submit="verify_code"]))
    end

    test "copying the key pushes it to the clipboard hook and confirms", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      key = Base.encode32(secret(lv), padding: false)

      html = lv |> element(~s(button[phx-click="copy_manual_key"])) |> render_click()

      assert_push_event(lv, "copy_to_clipboard", %{text: ^key})
      assert html =~ "Key copied to clipboard"
    end

    test "each visit generates a fresh secret", %{conn: conn} do
      {:ok, lv1, _} = live(conn, ~p"/account/two-factor/setup")
      {:ok, lv2, _} = live(conn, ~p"/account/two-factor/setup")

      refute secret(lv1) == secret(lv2)
    end
  end

  describe "step 2: verify" do
    setup :register_and_log_in_user

    test "Next reveals the code form", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")

      html = next(lv)

      assert html =~ "Step 2 of 3"
      assert has_element?(lv, ~s(form[phx-submit="verify_code"]))
    end

    test "blank and malformed codes are refused and nothing is enabled", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      next(lv)

      for bad <- ["", "abcdef", "12"] do
        html = lv |> verify_form(bad) |> render_submit()
        assert html =~ "Invalid code"
      end

      assert has_element?(lv, ~s(form[phx-submit="verify_code"]))
      refute User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "a code with surrounding spaces is accepted (trimmed)", %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      next(lv)

      html = lv |> verify_form(" #{valid_totp_code(secret(lv))} ") |> render_submit()

      assert html =~ "Step 3 of 3"
      assert User.totp_enabled?(Accounts.get_user!(user.id))
    end

    test "the verified secret is the one stored, encrypted, and decrypts to the QR secret",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      shown = secret(lv)

      enrol(lv)

      stored = Accounts.get_user!(user.id)
      assert {:ok, ^shown} = Totp.get_decrypted_secret(stored)
      refute stored.encrypted_totp_secret == shown
    end
  end

  describe "2FA deadline" do
    test "enabling 2FA clears the enforcement deadline on the user's memberships", %{conn: conn} do
      %{user: user, membership: membership} = user_with_organization_fixture()
      future = DateTime.utc_now() |> DateTime.add(86_400, :second) |> DateTime.truncate(:second)
      membership |> Ecto.Changeset.change(totp_required_by: future) |> Estimate.Repo.update!()

      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/account/two-factor/setup")

      # a refused code must leave the deadline in place
      next(lv)
      lv |> verify_form("000000") |> render_submit()

      assert Estimate.Repo.get!(Estimate.Accounts.Membership, membership.id).totp_required_by

      lv |> verify_form(valid_totp_code(secret(lv))) |> render_submit()

      assert is_nil(
               Estimate.Repo.get!(Estimate.Accounts.Membership, membership.id).totp_required_by
             )
    end
  end

  describe "step 3: backup codes" do
    setup :register_and_log_in_user

    test "shows ten distinct codes, stored only as hashes, each usable once",
         %{conn: conn, user: user} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      html = enrol(lv)

      codes = :sys.get_state(lv.pid).socket.assigns.backup_codes
      assert length(Enum.uniq(codes)) == 10
      assert Enum.all?(codes, &(html =~ &1))

      stored = Accounts.get_user!(user.id)
      refute Enum.any?(codes, &(stored.totp_backup_codes =~ &1))
      assert {:ok, remaining} = Totp.verify_backup_code(hd(codes), Totp.get_backup_hashes(stored))
      assert length(remaining) == 9
    end

    test "Done stays blocked until the user confirms the codes are saved", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      enrol(lv)

      assert has_element?(lv, ~s(button[phx-click="finish_setup"][disabled]))
      # a forged click must not navigate either
      render_hook(lv, "finish_setup", %{})
      refute_redirected(lv)

      lv |> element(~s(input[phx-click="toggle_saved"])) |> render_click()
      refute has_element?(lv, ~s(button[phx-click="finish_setup"][disabled]))

      lv |> element(~s(input[phx-click="toggle_saved"])) |> render_click()
      assert has_element?(lv, ~s(button[phx-click="finish_setup"][disabled]))
    end

    test "Done after confirming goes back to account settings with a flash", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/account/two-factor/setup")
      enrol(lv)
      lv |> element(~s(input[phx-click="toggle_saved"])) |> render_click()

      lv |> element(~s(button[phx-click="finish_setup"])) |> render_click()

      flash = assert_redirect(lv, ~p"/account")
      assert flash["info"] =~ "Two-factor authentication enabled"
    end
  end

  describe "regenerating for an enrolled user" do
    test "re-running setup replaces the secret and backup codes; old ones stop working",
         %{conn: conn} do
      %{user: user, backup_codes: old_codes, secret: old_secret} = user_with_totp_fixture()
      conn = log_in_user(conn, user)

      {:ok, account, _} = live(conn, ~p"/account")

      {:ok, lv, _} =
        account
        |> element(~s(a[href="/account/two-factor/setup"]))
        |> render_click()
        |> follow_redirect(conn)

      enrol(lv)

      stored = Accounts.get_user!(user.id)
      new_secret = secret(lv)
      assert {:ok, ^new_secret} = Totp.get_decrypted_secret(stored)
      refute new_secret == old_secret
      assert :error = Totp.verify_backup_code(hd(old_codes), Totp.get_backup_hashes(stored))

      new_codes = :sys.get_state(lv.pid).socket.assigns.backup_codes
      assert {:ok, _} = Totp.verify_backup_code(hd(new_codes), Totp.get_backup_hashes(stored))
    end
  end
end
