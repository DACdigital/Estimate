defmodule Estimate.OrganizationsMemberByEmailTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  alias Estimate.Organizations

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture(%{email: "jan.kowalski@example.com"})
    _ = membership_fixture(member, org)
    %{owner: owner, org: org, member: member}
  end

  test "finds a member of the org with the user preloaded", %{org: org, member: member} do
    assert %{role: "member", user: %{id: id, email: "jan.kowalski@example.com"}} =
             Organizations.get_member_by_email(org.id, "jan.kowalski@example.com")

    assert id == member.id
  end

  test "matches case-insensitively and ignores surrounding whitespace", %{
    org: org,
    member: member
  } do
    assert %{user: %{id: id}} =
             Organizations.get_member_by_email(org.id, "  Jan.Kowalski@EXAMPLE.com \n")

    assert id == member.id
  end

  test "a user who exists but belongs to another org is not found", %{org: org} do
    %{user: outsider} = user_with_organization_fixture()
    assert Organizations.get_member_by_email(org.id, outsider.email) == nil
  end

  test "an unknown email is not found", %{org: org} do
    assert Organizations.get_member_by_email(org.id, "nobody@example.com") == nil
  end
end
