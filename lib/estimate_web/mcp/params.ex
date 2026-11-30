defmodule EstimateWeb.MCP.Params do
  @moduledoc "Tool params → context attrs"

  alias EstimateWeb.MCP.Write

  @doc """
  Takes the listed keys from `params` and stringifies them for the context
  changeset. A key present with `nil` is kept; an absent key is omitted.
  """
  @spec attrs(map, [atom]) :: %{String.t() => term}
  def attrs(params, keys) do
    params |> Map.take(keys) |> Map.new(fn {k, v} -> {to_string(k), v} end)
  end

  @doc """
  Optional currency change. No `:currency` key means no change (`{:ok, %{}}`);
  a present key (code, blank or nil) resolves via `Write.resolve_currency/2`
  and lands under `attr_key`.
  """
  @spec currency_change(map, Ecto.UUID.t(), String.t()) ::
          {:ok, %{optional(String.t()) => Ecto.UUID.t() | nil}} | {:error, String.t()}
  def currency_change(params, org_id, attr_key) do
    case Map.fetch(params, :currency) do
      :error ->
        {:ok, %{}}

      {:ok, code} ->
        with {:ok, id} <- Write.resolve_currency(code, org_id), do: {:ok, %{attr_key => id}}
    end
  end

  # Anubis hands numeric params in as native floats. `to_string/1` on a float
  # always keeps a `.0` (Elixir never prints a bare integer for a float), and
  # `:decimal` casting preserves that scale verbatim through insert + reload
  # (Postgres `numeric` with no declared scale stores exactly what it's
  # given) — so a whole-number value would otherwise serialize back as
  # "100.0" instead of "100". Drop the fraction when the value is integral.
  @doc "Whole-number floats become integers; fractions and integers pass through."
  @spec num(number) :: number
  def num(n) when n == trunc(n), do: trunc(n)
  def num(n), do: n
end
