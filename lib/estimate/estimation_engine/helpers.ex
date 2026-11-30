defmodule Estimate.EstimationEngine.Helpers do
  @moduledoc false

  import Ecto.Query, only: [where: 3, select: 3]
  alias Estimate.Repo

  @doc """
  Wraps a repo result with a broadcast on success.
  """
  def with_broadcast(result, estimation_id, event_fn) do
    case result do
      {:ok, record} ->
        Estimate.EstimationEngine.broadcast(estimation_id, event_fn.(record))
        {:ok, record}

      error ->
        error
    end
  end

  @doc """
  Appends: when `attrs` carry no position (absent or nil), puts
  `max(position) + 1` among rows of `schema` sharing `parent_field`
  (0 when none). An explicit position, including 0, is kept. Keeps the
  caller's key style (string or atom). Call inside the org context, next
  to the insert. No lock: concurrent creates may share a number; the
  order_by tie-breakers keep ordering stable.
  """
  def put_next_position(attrs, schema, parent_field, parent_key) do
    parent_id = get_attr(attrs, parent_key)

    cond do
      get_attr(attrs, :position) != nil ->
        attrs

      match?({:ok, _}, Ecto.UUID.cast(parent_id)) ->
        next =
          schema
          |> where([r], field(r, ^parent_field) == ^parent_id)
          |> select([r], max(r.position))
          |> Repo.one()
          |> case do
            nil -> 0
            max -> max + 1
          end

        put_attr(attrs, :position, next)

      true ->
        attrs
    end
  end

  defp get_attr(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, to_string(key))

  defp put_attr(attrs, key, value) do
    if Enum.any?(Map.keys(attrs), &is_atom/1),
      do: Map.put(attrs, key, value),
      else: Map.put(attrs, to_string(key), value)
  end

  @doc """
  Builds and executes a Multi for creating an estimation with roles and optional epics/tasks.
  """
  def build_estimation_multi(attrs, roles_fn, opts \\ []) do
    alias Estimate.EstimationEngine.{Estimation, Estimations}
    alias Estimate.Search

    Repo.ensure_org_context(fn ->
      attrs = Estimations.prepare_estimation_attrs(attrs)

      multi =
        Ecto.Multi.new()
        |> Ecto.Multi.insert(:estimation, Estimation.changeset(%Estimation{}, attrs))
        |> Ecto.Multi.run(:roles, fn _repo, %{estimation: estimation} ->
          roles_fn.(estimation)
        end)

      multi =
        case Keyword.get(opts, :epics_fn) do
          nil ->
            multi

          epics_fn ->
            Ecto.Multi.run(multi, :epics_tasks, fn _repo, %{estimation: estimation} ->
              epics_fn.(estimation)
            end)
        end

      case Repo.transaction(multi) do
        {:ok, %{estimation: estimation}} ->
          estimation = Repo.preload(estimation, project: :customer)
          Search.index_estimation(estimation)
          {:ok, estimation}

        {:error, _op, changeset, _} ->
          {:error, changeset}
      end
    end)
  end
end
