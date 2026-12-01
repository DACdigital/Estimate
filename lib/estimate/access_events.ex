defmodule Estimate.AccessEvents do
  @moduledoc """
  Best-effort push of "this user's access changed" to their open LiveViews.

  Contexts call `broadcast/1` AFTER the change committed (never inside an open
  transaction, never for a failed operation). The receiving LiveView re-reads
  the live role itself (`EstimateWeb.LiveAccess`), so a spurious or lost
  message is harmless: the per-event check remains the guarantee.
  """

  @pubsub Estimate.PubSub

  @doc "The PubSub topic of one user's access changes."
  @spec topic(String.t()) :: String.t()
  def topic(user_id), do: "user_access:" <> user_id

  @doc "Subscribes the calling process to the user's access changes."
  @spec subscribe(String.t()) :: :ok
  def subscribe(user_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(user_id))

  @doc "Tells every subscribed process that the user's access changed."
  @spec broadcast(String.t()) :: :ok
  def broadcast(user_id) do
    # best effort: a failed broadcast is not an error for the caller
    _ = Phoenix.PubSub.broadcast(@pubsub, topic(user_id), {:access_changed, user_id})
    :ok
  end

  @doc """
  Passes `result` through; when it is `{:ok, value}`, tells the users that
  `user_ids_fun.(value)` returns (duplicates collapsed). Use it as the LAST step
  of a context function, after its transaction has returned.
  """
  @spec broadcast_on_ok(term(), (term() -> [String.t()])) :: term()
  def broadcast_on_ok({:ok, value} = result, user_ids_fun) do
    value |> user_ids_fun.() |> Enum.uniq() |> Enum.each(&broadcast/1)
    result
  end

  def broadcast_on_ok(result, _user_ids_fun), do: result
end
