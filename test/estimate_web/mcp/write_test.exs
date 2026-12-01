defmodule EstimateWeb.MCP.WriteTest do
  # Write.execute/3: the shared pipeline of every write tool -- scope, kill switch, gate,
  # mutation, uniform rendering. The run_fun below stands in for a tool's mutation.
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, MCPFixtures, MCPTestHelpers}

  alias Estimate.MCP.OAuth.Scopes
  alias EstimateWeb.MCP.Write

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    org = enable_mcp_write(org)
    %{user: user, org: org, frame: mcp_frame(user, org)}
  end

  defp run(frame, gate \\ fn _ -> :ok end, run_fun) do
    {:reply, response, ^frame} = Write.execute(frame, gate, run_fun)
    response
  end

  test "a successful mutation renders its map as JSON", %{frame: frame} do
    response = run(frame, fn _claims -> {:ok, %{"name" => "Ada"}} end)

    refute response.isError
    assert json_content(response) == %{"name" => "Ada"}
  end

  test "the run_fun receives the caller's claims", %{frame: frame, user: user, org: org} do
    response =
      run(frame, fn claims -> {:ok, %{"user" => claims.user_id, "org" => claims.org_id}} end)

    assert json_content(response) == %{"user" => user.id, "org" => org.id}
  end

  test "a read-only connection is refused before the gate or the mutation run", %{
    user: user,
    org: org
  } do
    frame = mcp_frame(user, org, "owner", Scopes.read_only())

    response =
      run(
        frame,
        fn _ -> flunk("gate must not run") end,
        fn _ -> flunk("mutation must not run") end
      )

    assert response.isError
    assert json_error(response) =~ "authorized read-only"
  end

  test "an organization with writes off is refused before the mutation", %{
    user: user,
    org: org
  } do
    {:ok, org} =
      Estimate.Organizations.update_mcp_write_settings(org, %{mcp_write_enabled: false})

    response = run(mcp_frame(user, org), fn _ -> flunk("mutation must not run") end)

    assert response.isError
    assert json_error(response) == "MCP writes are disabled for this organization"
  end

  test "a failing gate refuses the mutation", %{frame: frame} do
    response =
      run(frame, fn _ -> {:error, :unauthorized} end, fn _ -> flunk("mutation must not run") end)

    assert response.isError
    assert json_error(response) == "not authorized"
  end

  test "a record that does not exist is a plain not found", %{frame: frame} do
    response = run(frame, fn _ -> {:error, :not_found} end)

    assert json_error(response) == "not found"
  end

  test "a missing row raised inside the mutation is a not found, not a crash", %{frame: frame} do
    response =
      run(frame, fn _ -> Estimate.Repo.get!(Estimate.CRM.Customer, Ecto.UUID.generate()) end)

    assert response.isError
    assert json_error(response) == "not found"
  end

  test "an id that is not a UUID raised inside the mutation is a not found, not a crash", %{
    frame: frame
  } do
    response = run(frame, fn _ -> Estimate.Repo.get!(Estimate.CRM.Customer, "not-a-uuid") end)

    assert response.isError
    assert json_error(response) == "not found"
  end

  test "changeset errors are listed per field", %{frame: frame} do
    changeset =
      {%{}, %{name: :string}}
      |> Ecto.Changeset.cast(%{}, [:name])
      |> Ecto.Changeset.validate_required([:name])

    response = run(frame, fn _ -> {:error, %{changeset | action: :insert}} end)

    assert response.isError
    assert json_error(response) =~ "name"
  end

  test "each domain error has its own message", %{frame: frame} do
    expected = [
      {:last_owner, "cannot remove or demote the last project owner"},
      {:member_not_found, "no organization member with that email"},
      {:not_a_member, "no organization member with that email"},
      {:not_a_project_member, "not a project member"},
      {:already_a_project_member,
       "already a project member; use update_project_member to change the role"},
      {:self_change, "you cannot change your own project access"},
      {"a ready-made message", "a ready-made message"}
    ]

    for {reason, message} <- expected do
      response = run(frame, fn _ -> {:error, reason} end)
      assert response.isError
      assert json_error(response) == message
    end
  end

  test "an error shape nobody planned for renders a generic failure instead of raising", %{
    frame: frame
  } do
    response = run(frame, fn _ -> {:error, {:something, :unexpected}} end)

    assert response.isError
    assert json_error(response) == "operation failed"
  end
end
