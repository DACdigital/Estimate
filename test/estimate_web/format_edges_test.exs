defmodule EstimateWeb.FormatEdgesTest do
  # Edges of EstimateWeb.Format not covered by format_test.exs / format_out_of_range_test.exs.
  use ExUnit.Case, async: true

  alias EstimateWeb.Format

  describe "parse_decimal/1" do
    test "trailing whitespace is tolerated, trailing garbage is zero" do
      assert Decimal.equal?(Format.parse_decimal("1.5 "), Decimal.new("1.5"))
      assert Decimal.equal?(Format.parse_decimal("1.5\t"), Decimal.new("1.5"))
      assert Decimal.equal?(Format.parse_decimal("1.5x"), Decimal.new(0))
      assert Decimal.equal?(Format.parse_decimal("x1.5"), Decimal.new(0))
    end
  end

  describe "decimal_to_number/1" do
    test "a value too large for any float degrades to 0" do
      # 1E+400 is beyond what Decimal can turn into a float: no raise, 0
      assert Format.decimal_to_number(Decimal.new("1E+400")) == 0
    end
  end
end
