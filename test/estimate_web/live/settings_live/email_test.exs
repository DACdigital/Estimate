defmodule EstimateWeb.SettingsLive.EmailTest do
  # async: false — the SMTP stub is registered through Application env (global),
  # which is what makes it reachable from the LiveView process.
  use EstimateWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Organizations
  alias Estimate.Repo
  alias Estimate.TestSupport.SMTPAdapterStub

  setup :register_and_log_in_org_owner

  defp email_path(org), do: ~p"/org/#{org.id}/settings/email"

  defp smtp_org(org, password \\ "s3cret-pass") do
    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => "smtp.example.test",
        "smtp_port" => "2525",
        "smtp_username" => "mailer",
        "smtp_password" => password,
        "smtp_from_email" => "noreply@example.test"
      })

    org
  end

  defp save_form(lv, params),
    do: lv |> form("#email-settings-form", %{"email" => params}) |> render_submit()

  describe "admin saving settings" do
    test "stores the settings, encrypts the password and shows it masked", %{conn: conn, org: org} do
      {:ok, lv, html} = live(conn, email_path(org))
      assert html =~ "App password"
      refute html =~ "Connected"
      refute has_element?(lv, "button", "Send Test")

      html =
        save_form(lv, %{
          "smtp_host" => "smtp.example.test",
          "smtp_port" => "2525",
          "smtp_username" => "mailer",
          "smtp_password" => "s3cret-pass",
          "smtp_from_name" => "Acme Mail",
          "smtp_from_email" => "noreply@example.test"
        })

      assert html =~ "Email settings saved"
      assert html =~ "Connected"
      assert html =~ "Paste new password to replace"
      refute html =~ "s3cret-pass"
      assert has_element?(lv, "button", "Send Test")

      saved = Repo.reload!(org)
      assert saved.smtp_host == "smtp.example.test"
      assert saved.smtp_port == 2525
      assert saved.smtp_username == "mailer"
      assert saved.smtp_from_name == "Acme Mail"
      assert saved.smtp_from_email == "noreply@example.test"
      assert is_binary(saved.encrypted_smtp_password)
      refute saved.encrypted_smtp_password == "s3cret-pass"
      refute String.contains?(saved.encrypted_smtp_password, "s3cret-pass")
      assert Organizations.get_decrypted_smtp_password(saved) == "s3cret-pass"
    end

    test "leaving the password blank keeps the stored secret (ciphertext untouched)", %{
      conn: conn,
      org: org
    } do
      org = smtp_org(org)
      before = Repo.reload!(org)

      {:ok, lv, html} = live(conn, email_path(org))
      # The only wording the page offers about the stored password is "replace".
      assert html =~ "Paste new password to replace"

      html =
        save_form(lv, %{
          "smtp_host" => "smtp2.example.test",
          "smtp_password" => ""
        })

      assert html =~ "Email settings saved"

      after_save = Repo.reload!(org)
      assert after_save.smtp_host == "smtp2.example.test"
      assert after_save.encrypted_smtp_password == before.encrypted_smtp_password
      assert after_save.smtp_password_nonce == before.smtp_password_nonce
      assert after_save.smtp_key_version == before.smtp_key_version
      assert Organizations.get_decrypted_smtp_password(after_save) == "s3cret-pass"
    end

    test "a pasted password replaces the stored one", %{conn: conn, org: org} do
      org = smtp_org(org)
      before = Repo.reload!(org)

      {:ok, lv, _} = live(conn, email_path(org))
      save_form(lv, %{"smtp_password" => "brand-new-pass"})

      after_save = Repo.reload!(org)
      refute after_save.encrypted_smtp_password == before.encrypted_smtp_password
      assert Organizations.get_decrypted_smtp_password(after_save) == "brand-new-pass"
    end

    test "an invalid from-address or port is rejected and nothing is stored", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, email_path(org))

      html =
        save_form(lv, %{"smtp_host" => "smtp.example.test", "smtp_from_email" => "not-an-email"})

      refute html =~ "Email settings saved"
      refute Repo.reload!(org).smtp_host

      html = save_form(lv, %{"smtp_host" => "smtp.example.test", "smtp_port" => "70000"})
      refute html =~ "Email settings saved"
      refute Repo.reload!(org).smtp_host
    end
  end

  describe "Send Test" do
    setup %{org: org} do
      SMTPAdapterStub.stub({:ok, "queued"})
      %{org: smtp_org(org)}
    end

    test "delivers a test e-mail to the admin through the org's relay and flashes success", %{
      conn: conn,
      org: org,
      user: user
    } do
      {:ok, lv, _} = live(conn, email_path(org))

      html = lv |> element("button", "Send Test") |> render_click()

      assert html =~ "Test email sent to #{user.email}"
      assert_receive {:smtp_delivery, %Swoosh.Email{} = email, config}
      assert [{_, to}] = email.to
      assert to == user.email
      assert email.subject =~ "Test email from"
      assert config[:relay] == "smtp.example.test"
      assert config[:port] == 2525
      assert config[:username] == "mailer"
      assert config[:password] == "s3cret-pass"
    end

    test "a relay failure flashes the described reason and logs the raw one", %{
      conn: conn,
      org: org
    } do
      SMTPAdapterStub.stub({:error, :no_relay})
      {:ok, lv, _} = live(conn, email_path(org))

      log =
        capture_log(fn ->
          html = lv |> element("button", "Send Test") |> render_click()
          assert html =~ "Email failed: no SMTP host is configured"
          refute html =~ "Test email sent"
        end)

      assert log =~ "SMTP test email failed"
      assert log =~ ":no_relay"
    end

    test "an authentication failure flashes the auth text", %{conn: conn, org: org} do
      SMTPAdapterStub.stub(
        {:error, {:send, {:permanent_failure, "smtp.example.test", :auth_failed}}}
      )

      {:ok, lv, _} = live(conn, email_path(org))

      capture_log(fn ->
        html = lv |> element("button", "Send Test") |> render_click()
        assert html =~ "Email failed: the SMTP server rejected the username or password"
      end)
    end
  end

  describe "non-admin" do
    test "a member is redirected to the general settings page with an error", %{org: org} do
      member = user_fixture()
      membership_fixture(member, org, "member")
      conn = log_in_user(build_conn(), member)

      assert {:error, {:live_redirect, %{to: to, flash: %{"error" => "Not authorized"}}}} =
               live(conn, email_path(org))

      assert to == ~p"/org/#{org.id}/settings"
    end
  end
end
