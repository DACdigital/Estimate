defmodule EstimateWeb.FormatOutOfRangeTest do
  use ExUnit.Case, async: true

  alias EstimateWeb.Format

  @eur %{symbol: "€", symbol_position: "prefix"}
  @pln %{symbol: "zł", symbol_position: "suffix"}

  # Stored values beyond the Decimal context precision (34 digits) must render,
  # never raise (decimal 3 raises from Decimal.round/3 there).
  describe "1E+40" do
    setup do: %{huge: Decimal.new("1E+40")}

    test "format_cost/2 renders scientific, wrapped in the currency", %{huge: huge} do
      assert Format.format_cost(huge, nil) == "$1E+40"
      assert Format.format_cost(huge, @pln) == "1E+40zł"
      assert Format.format_cost(Decimal.negate(huge), @eur) == "-€1E+40"
    end

    test "format_hours/1 and format_hours_with_unit/1", %{huge: huge} do
      assert Format.format_hours(huge) == "1E+40"
      assert Format.format_hours_with_unit(huge) == "1E+40h"
    end

    test "format_percent/1 and decimal_to_number/1 do not raise", %{huge: huge} do
      assert Format.format_percent(huge) == 0
      assert is_number(Format.decimal_to_number(huge))
    end
  end
end
