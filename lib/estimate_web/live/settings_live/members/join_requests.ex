defmodule EstimateWeb.SettingsLive.Members.JoinRequests do
  @moduledoc "Event handlers for approving/rejecting organization join requests."
  use EstimateWeb, :live_handlers

  alias Estimate.Organizations

  def approve_request(socket, %{"id" => id}) do
    require_admin(socket, fn ->
      org_id = socket.assigns.org_id

      with %{} = request <- Organizations.get_join_request(id, org_id),
           {:ok, _} <- Organizations.approve_join_request(request, socket.assigns.current_user.id) do
        members = Organizations.list_organization_members(org_id)
        join_requests = Organizations.list_pending_join_requests(org_id)

        {:noreply,
         socket
         |> put_flash(:info, "Request approved!")
         |> assign(:members, members)
         |> assign(:join_requests, join_requests)}
      else
        # vanished, or already approved/rejected by someone else
        r when r in [nil, {:error, :not_pending}] -> {:noreply, already_handled(socket)}
        {:error, _} -> {:noreply, put_flash(socket, :error, "Could not approve request")}
      end
    end)
  end

  def reject_request(socket, %{"id" => id}) do
    require_admin(socket, fn ->
      org_id = socket.assigns.org_id

      with %{} = request <- Organizations.get_join_request(id, org_id),
           {:ok, _} <- Organizations.reject_join_request(request, socket.assigns.current_user.id) do
        {:noreply,
         socket
         |> put_flash(:info, "Request rejected")
         |> assign(:join_requests, Organizations.list_pending_join_requests(org_id))}
      else
        r when r in [nil, {:error, :not_pending}] -> {:noreply, already_handled(socket)}
        {:error, _} -> {:noreply, put_flash(socket, :error, "Could not reject request")}
      end
    end)
  end

  # Refreshes the pending list (the clicked row is stale) and says why nothing happened.
  defp already_handled(socket) do
    socket
    |> assign(:join_requests, Organizations.list_pending_join_requests(socket.assigns.org_id))
    |> assign(:members, Organizations.list_organization_members(socket.assigns.org_id))
    |> put_flash(:error, "This request was already handled")
  end
end
