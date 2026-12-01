defmodule EstimateWeb.LiveAccess do
  @moduledoc """
  Compares the user's LIVE organization (and tracked project) role with the
  copy taken when the LiveView mounted, before every event and every live
  navigation.

  A LiveView reads the role once, at mount. Without this hook a demoted or
  removed admin keeps their powers in an open tab until it is reloaded. On a
  mismatch (role changed either way, membership gone, collaborator row added,
  changed or removed) the event is dropped, an info flash is set and the
  socket navigates to the current path (with query string): the fresh mount
  decides what the user may now see.

  On a refused live patch the reload target is the PATCH target (the path the
  user was moving to), not the page they were on. A halted event sends no reply
  to the client.

  Pushed changes: when connected, the LiveView also subscribes to
  `Estimate.AccessEvents` for the user. `{:access_changed, _}` runs the same
  comparison, so a role, membership or collaborator change reaches an open tab
  without any client event; a spurious message is harmless (equal snapshot, no
  reload). Every other message passes through to the LiveView's own
  `handle_info/2`. Delivery is best effort; the per-event check is the guarantee.

  Attached from `EstimateWeb.OrgAuth`. A page that keeps a project-role flag
  calls `track_project/3` with the collaborator it read.

  Cost: one indexed query per event (`Organizations.live_access/3`).

  Stateful LiveComponents (`phx-target={@myself}`) bypass LiveView-level
  hooks; see the notes in the batch 6 spec (A1) for the audit of those. The
  search box checks the live role itself and sends `{:access_changed, user_id}`
  to its LiveView on a mismatch.
  """

  import Phoenix.LiveView

  alias Estimate.{AccessEvents, Organizations}

  @flash "Your access has changed — the page was reloaded."

  @doc "Takes the mount-time snapshot from `current_membership` and attaches the hooks."
  @spec attach(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def attach(socket) do
    if connected?(socket), do: AccessEvents.subscribe(socket.assigns.current_user.id)

    socket
    |> put_private(:live_access, {socket.assigns.current_membership.role, nil})
    |> put_private(:live_access_project_id, nil)
    |> put_private(:live_access_fresh, true)
    |> attach_hook(:live_access_event, :handle_event, &on_event/3)
    |> attach_hook(:live_access_params, :handle_params, &on_params/3)
    |> attach_hook(:live_access_info, :handle_info, &on_info/2)
  end

  @doc """
  Registers the project whose collaborator role the page keeps.

  `collaborator` is the row the page ALREADY read and derived its permission
  flags from (or `nil`); its role goes into the snapshot without a re-query, so
  the snapshot can never be newer than the flags. The organization half of the
  snapshot is kept as `attach/1` took it.
  """
  @spec track_project(Phoenix.LiveView.Socket.t(), String.t(), struct() | nil) ::
          Phoenix.LiveView.Socket.t()
  def track_project(socket, project_id, collaborator) do
    {org_role, _} = socket.private.live_access

    socket
    |> put_private(:live_access_project_id, project_id)
    |> put_private(:live_access, {org_role, collaborator && collaborator.role})
  end

  @doc """
  Stores the organization role of `membership` in the snapshot, without a query.

  `membership` is the row the page ALREADY holds and derives its flags from;
  the project half of the snapshot is kept.
  """
  @spec track_membership(Phoenix.LiveView.Socket.t(), Estimate.Accounts.Membership.t()) ::
          Phoenix.LiveView.Socket.t()
  def track_membership(socket, %Estimate.Accounts.Membership{} = membership) do
    {_, project_role} = socket.private.live_access
    put_private(socket, :live_access, {membership.role, project_role})
  end

  defp on_event(_event, _params, socket), do: verify(socket)

  # Only the access message is ours (and never reaches the LiveView's own
  # handle_info); anything else, e.g. the estimator sync messages, passes on.
  defp on_info({:access_changed, _user_id}, socket) do
    case verify(socket) do
      {:cont, socket} -> {:halt, socket}
      halted -> halted
    end
  end

  defp on_info(_message, socket), do: {:cont, socket}

  # The first call follows a (dead or connected) mount, when the snapshot is
  # fresh: remember the path, skip the query.
  defp on_params(_params, uri, socket) do
    socket = put_private(socket, :live_access_path, request_path(uri))

    if socket.private[:live_access_fresh] do
      {:cont, put_private(socket, :live_access_fresh, false)}
    else
      verify(socket)
    end
  end

  defp verify(socket) do
    if read_live(socket) == socket.private.live_access do
      {:cont, socket}
    else
      {:halt,
       socket
       |> put_flash(:info, @flash)
       |> push_navigate(to: socket.private.live_access_path)}
    end
  end

  defp read_live(socket) do
    Organizations.live_access(
      socket.assigns.current_user.id,
      socket.assigns.org_id,
      socket.private[:live_access_project_id]
    )
  end

  defp request_path(uri) do
    %URI{path: path, query: query} = URI.parse(uri)
    if query in [nil, ""], do: path, else: path <> "?" <> query
  end
end
