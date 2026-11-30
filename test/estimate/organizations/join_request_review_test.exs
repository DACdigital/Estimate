defmodule Estimate.Organizations.JoinRequestReviewTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts.JoinRequest
  alias Estimate.Organizations
  alias Estimate.Repo

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    requester = user_fixture()
    {:ok, request} = Organizations.create_join_request(requester.id, org.id)
    %{owner: owner, org: org, requester: requester, request: request}
  end

  test "rejecting a pending request marks it rejected", %{owner: owner, request: request} do
    assert {:ok, %JoinRequest{status: "rejected"}} =
             Organizations.reject_join_request(request, owner.id)

    assert Repo.get!(JoinRequest, request.id).status == "rejected"
  end

  test "rejecting after approval is refused; the request and the membership stay", %{
    owner: owner,
    org: org,
    requester: requester,
    request: request
  } do
    assert {:ok, _} = Organizations.approve_join_request(request, owner.id)

    # the caller still holds the struct it read while the request was pending
    assert Organizations.reject_join_request(request, owner.id) == {:error, :not_pending}

    assert Repo.get!(JoinRequest, request.id).status == "approved"
    assert Organizations.get_user_membership(requester.id, org.id)
  end

  test "rejecting twice: the second is :not_pending, the reviewer is not overwritten", %{
    owner: owner,
    org: org,
    request: request
  } do
    other_admin = user_fixture()
    membership_fixture(other_admin, org, "admin")

    assert {:ok, _} = Organizations.reject_join_request(request, owner.id)
    assert Organizations.reject_join_request(request, other_admin.id) == {:error, :not_pending}
    assert Repo.get!(JoinRequest, request.id).reviewed_by_id == owner.id
  end

  test "a request deleted meanwhile is :not_pending", %{owner: owner, request: request} do
    Repo.delete!(request)
    assert Organizations.reject_join_request(request, owner.id) == {:error, :not_pending}
  end

  test "get_join_request/2 is scoped to the organization and tolerates malformed ids", %{
    org: org,
    request: request
  } do
    %{organization: other} = user_with_organization_fixture()

    assert %JoinRequest{id: id} = Organizations.get_join_request(request.id, org.id)
    assert id == request.id
    assert Organizations.get_join_request(request.id, other.id) == nil
    assert Organizations.get_join_request("not-a-uuid", org.id) == nil
  end
end
