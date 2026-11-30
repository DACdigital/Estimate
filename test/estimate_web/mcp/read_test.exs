defmodule EstimateWeb.MCP.ReadTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  import Estimate.MCPFixtures
  import Estimate.MCPTestHelpers

  alias EstimateWeb.MCP.Read

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    %{frame: mcp_frame(user, org), user: user, org: org}
  end

  describe "fetch/3" do
    test "a map is rendered as the JSON body; fun receives the claims", %{
      frame: frame,
      user: user,
      org: org
    } do
      assert {:reply, resp, ^frame} =
               Read.fetch(frame, "thing not found", fn claims ->
                 %{user_id: claims.user_id, org_id: claims.org_id}
               end)

      refute resp.isError
      assert json_content(resp) == %{"user_id" => user.id, "org_id" => org.id}
    end

    test "{:error, :not_found} renders the label", %{frame: frame} do
      assert {:reply, resp, ^frame} =
               Read.fetch(frame, "thing not found", fn _ -> {:error, :not_found} end)

      assert resp.isError
      assert json_error(resp) == "thing not found"
    end

    test "Ecto.NoResultsError renders the label", %{frame: frame} do
      {:reply, resp, _} =
        Read.fetch(frame, "thing not found", fn %{org_id: org_id} ->
          Estimate.CRM.get_customer!(Ecto.UUID.generate(), org_id)
        end)

      assert json_error(resp) == "thing not found"
    end

    test "a malformed id (CastError) renders the label", %{frame: frame} do
      {:reply, resp, _} =
        Read.fetch(frame, "thing not found", fn %{org_id: org_id} ->
          Estimate.CRM.get_customer!("not-a-uuid", org_id)
        end)

      assert json_error(resp) == "thing not found"
    end
  end

  describe "list/2" do
    test "renders the map; fun receives the claims", %{frame: frame, org: org} do
      assert {:reply, resp, ^frame} =
               Read.list(frame, fn claims -> %{items: [], org: claims.org_id} end)

      refute resp.isError
      assert json_content(resp) == %{"items" => [], "org" => org.id}
    end
  end
end
