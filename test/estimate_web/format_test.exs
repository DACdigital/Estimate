defmodule EstimateWeb.FormatTest do
  use ExUnit.Case, async: true

  alias EstimateWeb.EstimatorLive.Helpers
  alias EstimateWeb.Format

  defp dec(n), do: Decimal.new(n)

  @eur %{symbol: "€", symbol_position: "prefix"}
  @pln %{symbol: "zł", symbol_position: "suffix"}

  # input => {nil currency, € prefix, zł suffix}; pinned from the `number`-based implementation
  @format_cost_table [
    {"1500", {"$1,500.00", "€1,500.00", "1,500.00zł"}},
    {"0.5", {"$0.50", "€0.50", "0.50zł"}},
    {"1234567.891", {"$1,234,567.89", "€1,234,567.89", "1,234,567.89zł"}},
    {"999.995", {"$1,000.00", "€1,000.00", "1,000.00zł"}},
    {"0.005", {"$0.01", "€0.01", "0.01zł"}},
    {"0.004", {"$0.00", "€0.00", "0.00zł"}},
    {"-1500", {"-$1,500.00", "-€1,500.00", "-1,500.00zł"}},
    {"-0.5", {"-$0.50", "-€0.50", "-0.50zł"}},
    {"1E+3", {"$1,000.00", "€1,000.00", "1,000.00zł"}},
    {"12", {"$12.00", "€12.00", "12.00zł"}},
    {"1000000", {"$1,000,000.00", "€1,000,000.00", "1,000,000.00zł"}},
    {"0", {"-", "-", "-"}},
    {"0.00", {"-", "-", "-"}}
  ]

  describe "format_cost/2 exact output" do
    for {input, {plain, eur, pln}} <- @format_cost_table,
        {mod, mod_name} <- [
          {EstimateWeb.Format, "Format"},
          {EstimateWeb.EstimatorLive.Helpers, "EstimatorLive.Helpers"}
        ] do
      test "#{mod_name}: #{input}" do
        d = Decimal.new(unquote(input))
        assert unquote(mod).format_cost(d, nil) == unquote(plain)
        assert unquote(mod).format_cost(d, @eur) == unquote(eur)
        assert unquote(mod).format_cost(d, @pln) == unquote(pln)
      end
    end
  end

  describe "format_cost/2" do
    test "zero renders a dash" do
      assert Format.format_cost(dec(0), nil) == "-"
    end

    test "prefix currency (nil → $)" do
      assert Format.format_cost(dec(1500), nil) =~ "$"
      assert Format.format_cost(dec(1500), nil) =~ "1,500"
    end

    test "suffix currency appends the symbol" do
      currency = %{symbol: "zł", symbol_position: "suffix"}
      result = Format.format_cost(dec(1500), currency)
      assert String.ends_with?(result, "zł")
      assert result =~ "1,500"
    end
  end

  describe "format_rate/2" do
    test "nil currency uses $ prefix" do
      assert Format.format_rate(120, nil) == "$120/h"
    end

    test "prefix currency" do
      assert Format.format_rate(120, %{symbol: "€", symbol_position: "prefix"}) == "€120/h"
    end

    test "suffix currency" do
      assert Format.format_rate(120, %{symbol: "zł", symbol_position: "suffix"}) == "120zł/h"
    end
  end

  describe "format_hours/1" do
    test "zero → empty string" do
      assert Format.format_hours(dec(0)) == ""
    end

    test "whole → integer string" do
      assert Format.format_hours(dec(5)) == "5"
    end

    test "fractional → one decimal place" do
      assert Format.format_hours(Decimal.new("5.5")) == "5.5"
    end
  end

  describe "format_hours_with_unit/1" do
    test "zero → 0h" do
      assert Format.format_hours_with_unit(dec(0)) == "0h"
    end

    test "whole → one-decimal with h suffix" do
      assert Format.format_hours_with_unit(dec(5)) == "5.0h"
    end

    test "fractional → one-decimal with h suffix" do
      assert Format.format_hours_with_unit(Decimal.new("5.5")) == "5.5h"
    end
  end

  describe "format_percent/1" do
    test "rounds to whole integer" do
      assert Format.format_percent(Decimal.new("15.4")) == 15
      assert Format.format_percent(Decimal.new("15.6")) == 16
    end
  end

  describe "parse_decimal/1" do
    test "parses a numeric string" do
      assert Decimal.equal?(Format.parse_decimal("12.5"), Decimal.new("12.5"))
    end

    test "garbage → 0" do
      assert Decimal.equal?(Format.parse_decimal("abc"), dec(0))
    end

    test "nil → 0" do
      assert Decimal.equal?(Format.parse_decimal(nil), dec(0))
    end

    test "number input" do
      assert Decimal.equal?(Format.parse_decimal(7), dec(7))
    end

    test "a float does not raise: it is converted exactly" do
      assert Format.parse_decimal(1.5) == Decimal.new("1.5")
      assert Format.parse_decimal(0.0) == Decimal.new("0.0")
      assert Format.parse_decimal(-2.25) == Decimal.new("-2.25")
    end

    test "a float is its shortest round-trip form, never the binary expansion" do
      assert Format.parse_decimal(0.1) == Decimal.new("0.1")
      assert Decimal.equal?(Format.parse_decimal(1.0e-7), Decimal.new("1e-7"))
      assert Decimal.to_string(Format.parse_decimal(1.0e-7), :normal) == "0.0000001"
      assert Format.parse_decimal(0.1) |> Decimal.to_string() == "0.1"
    end

    test "an integer stays an integer" do
      assert Format.parse_decimal(2) == Decimal.new(2)
    end

    test "the estimator helpers delegate to the same function" do
      for input <- ["12.5", " 3 ", "abc", nil, 7, 1.5] do
        assert Helpers.parse_decimal(input) ==
                 Format.parse_decimal(input)
      end
    end
  end

  describe "parse_decimal/2" do
    test "nil → supplied default" do
      assert Format.parse_decimal(nil, :fallback) == :fallback
    end

    test "empty string → supplied default" do
      assert Format.parse_decimal("", :fallback) == :fallback
    end

    test "valid string → parsed decimal" do
      assert Decimal.equal?(Format.parse_decimal("9.9", dec(0)), Decimal.new("9.9"))
    end

    test "invalid string → supplied default" do
      assert Format.parse_decimal("nope", :fallback) == :fallback
    end

    test "non-string value (e.g. a Decimal) passes through unchanged" do
      assert Decimal.equal?(
               Format.parse_decimal(Decimal.new("3.3"), :fallback),
               Decimal.new("3.3")
             )
    end
  end

  describe "date/1" do
    test "formats a Date as `Mon DD, YYYY`" do
      assert Format.date(~D[2026-07-14]) == "Jul 14, 2026"
    end

    test "nil → empty string" do
      assert Format.date(nil) == ""
    end
  end

  describe "decimal_to_number/1" do
    test "whole → integer" do
      assert Format.decimal_to_number(dec(10)) === 10
    end

    test "fractional → float" do
      assert Format.decimal_to_number(Decimal.new("10.5")) === 10.5
    end
  end
end
