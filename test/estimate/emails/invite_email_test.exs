defmodule Estimate.Emails.InviteEmailTest do
  use ExUnit.Case, async: true

  alias Estimate.Emails.InviteEmail

  defp org(overrides \\ %{}) do
    Map.merge(
      %{name: "Acme <Co>", smtp_from_name: nil, smtp_from_email: "no-reply@acme.test"},
      overrides
    )
  end

  defp invite do
    %{
      email: "new@x.test",
      token: "tok123",
      role: "member",
      expires_at: ~U[2026-12-24 10:00:00Z]
    }
  end

  test "invite_email/3: recipient, sender falls back to the org name, subject, link and expiry in both bodies" do
    email = InviteEmail.invite_email(org(), invite(), "Ann <script>")

    assert email.to == [{"", "new@x.test"}]
    assert email.from == {"Acme <Co>", "no-reply@acme.test"}
    assert email.subject == "You've been invited to join Acme <Co>"

    url = EstimateWeb.Endpoint.url() <> "/invites/tok123"
    assert email.text_body =~ url
    assert email.html_body =~ ~s(href="#{url}")
    assert email.text_body =~ "December 24, 2026"
    assert email.html_body =~ "December 24, 2026"

    # HTML body is escaped, text body is not
    assert email.html_body =~ "Acme &lt;Co&gt;"
    assert email.html_body =~ "Ann &lt;script&gt;"
    refute email.html_body =~ "<script>"
    assert email.text_body =~ "Ann <script>"
    assert email.text_body =~ "Acme <Co>"
  end

  test "invite_email/3 uses smtp_from_name when set" do
    email = InviteEmail.invite_email(org(%{smtp_from_name: "Acme Team"}), invite(), "Ann")
    assert email.from == {"Acme Team", "no-reply@acme.test"}
  end

  test "test_email/2: recipient, subject, escaped org name in HTML" do
    email = InviteEmail.test_email(org(), "me@x.test")

    assert email.to == [{"", "me@x.test"}]
    assert email.from == {"Acme <Co>", "no-reply@acme.test"}
    assert email.subject == "Test email from Acme <Co>"
    assert email.html_body =~ "<strong>Acme &lt;Co&gt;</strong>"
    refute email.html_body =~ "Acme <Co>"
    assert email.text_body == "SMTP is working! This test email was sent from Acme <Co>."
  end
end
