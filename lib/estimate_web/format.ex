defmodule EstimateWeb.Format do
  @moduledoc """
  Canonical presentation formatters (currency, hours, percent, decimals).

  Consolidates formatting logic previously scattered across LiveViews and
  `EstimatorLive.Helpers`. Callers migrate onto this module cluster-by-cluster;
  once migration is complete the old copies are removed and this module is
  imported app-wide.
  """

  @doc "Formats a monetary Decimal with a currency's symbol/position. Zero → \"-\"."
  def format_cost(decimal, currency) do
    if Decimal.compare(decimal, 0) == :eq do
      "-"
    else
      symbol = if currency, do: currency.symbol, else: "$"
      position = if currency, do: currency.symbol_position, else: "prefix"
      sign = if Decimal.negative?(decimal), do: "-", else: ""
      amount = cost_amount(Decimal.abs(decimal))

      case position do
        "suffix" -> sign <> amount <> symbol
        _ -> sign <> symbol <> amount
      end
    end
  end

  # Plain, thousands-grouped, 2dp amount; scientific when the value is too large
  # for the Decimal context to round (never raises on a stored value).
  defp cost_amount(abs_decimal) do
    abs_decimal |> Decimal.round(2) |> Decimal.to_string(:normal) |> group_thousands()
  rescue
    Decimal.Error -> Decimal.to_string(abs_decimal, :scientific)
  end

  # "1234567.89" -> "1,234,567.89"
  defp group_thousands(amount) do
    [int | frac] = String.split(amount, ".")

    grouped =
      int
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.map_join(",", &Enum.join/1)
      |> String.reverse()

    Enum.join([grouped | frac], ".")
  end

  @doc "Formats an hourly rate like `$120/h`, honoring currency symbol position."
  def format_rate(rate, nil), do: "$#{rate}/h"

  def format_rate(rate, currency) do
    case currency.symbol_position do
      "suffix" -> "#{rate}#{currency.symbol}/h"
      _ -> "#{currency.symbol}#{rate}/h"
    end
  end

  @doc "Hours for tables: zero → \"\", whole → integer, otherwise 1 decimal place."
  def format_hours(decimal) do
    cond do
      Decimal.compare(decimal, 0) == :eq ->
        ""

      Decimal.rem(decimal, 1) |> Decimal.compare(0) == :eq ->
        decimal |> Decimal.round(0) |> Decimal.to_integer() |> to_string()

      true ->
        decimal |> Decimal.round(1) |> Decimal.to_string()
    end
  rescue
    Decimal.Error -> Decimal.to_string(decimal, :scientific)
  end

  @doc ~s(Hours with a unit suffix: zero → "0h", otherwise `"<1dp>h"`.)
  def format_hours_with_unit(decimal) do
    if Decimal.compare(decimal, 0) == :eq do
      "0h"
    else
      "#{hours_one_dp(decimal)}h"
    end
  end

  defp hours_one_dp(decimal) do
    decimal |> Decimal.round(1) |> Decimal.to_string()
  rescue
    Decimal.Error -> Decimal.to_string(decimal, :scientific)
  end

  @doc """
  Rounds a percentage Decimal to a whole integer. Percentages are validated to
  0..100 at the door; an out-of-range stored value degrades to 0, never raises.
  """
  def format_percent(decimal) do
    decimal |> Decimal.round(0) |> Decimal.to_integer()
  rescue
    _ in [Decimal.Error, ArgumentError] -> 0
  end

  @doc "Parses a value to Decimal, defaulting to 0 on any failure."
  def parse_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> decimal
      {decimal, remainder} -> if String.trim(remainder) == "", do: decimal, else: Decimal.new(0)
      :error -> Decimal.new(0)
    end
  end

  def parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  def parse_decimal(value) when is_float(value), do: Decimal.from_float(value)
  def parse_decimal(_), do: Decimal.new(0)

  @doc """
  Parses a value to Decimal, returning `default` on nil/empty/failure.

  Note: unlike `parse_decimal/1` (which treats trailing garbage like `"12abc"`
  as invalid → 0), this arity returns the parsed prefix for such input. This
  divergence is intentional — both are faithful copies of pre-existing behavior.
  """
  def parse_decimal(nil, default), do: default
  def parse_decimal("", default), do: default

  def parse_decimal(value, default) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, _} -> decimal
      :error -> default
    end
  end

  def parse_decimal(value, _default), do: value

  @doc ~S(Formats a Date/DateTime as `Jul 14, 2026`. nil → "".)
  def date(nil), do: ""
  def date(date), do: Calendar.strftime(date, "%b %d, %Y")

  @doc """
  Relative time for activity lines: "just now", "5 min ago", "3 h ago",
  "yesterday", "4 days ago", then the date from 7 days on. A time in the future
  reads "just now".
  """
  def time_ago(%DateTime{} = at, %DateTime{} = now \\ DateTime.utc_now()) do
    seconds = DateTime.diff(now, at)

    cond do
      seconds < 60 -> "just now"
      seconds < 3_600 -> "#{div(seconds, 60)} min ago"
      seconds < 86_400 -> "#{div(seconds, 3_600)} h ago"
      seconds < 2 * 86_400 -> "yesterday"
      seconds < 7 * 86_400 -> "#{div(seconds, 86_400)} days ago"
      true -> date(at)
    end
  end

  @doc "Converts a Decimal to an integer when whole, otherwise a float."
  def decimal_to_number(decimal) do
    if Decimal.equal?(Decimal.rem(decimal, 1), 0) do
      Decimal.to_integer(decimal)
    else
      Decimal.to_float(decimal)
    end
  rescue
    # out-of-range stored value (rem/to_float cannot represent it): best effort
    _ in [Decimal.Error, ArgumentError] -> out_of_range_number(decimal)
  end

  defp out_of_range_number(decimal) do
    Decimal.to_float(decimal)
  rescue
    _ in [Decimal.Error, ArgumentError] -> 0
  end
end
