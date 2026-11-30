defmodule Estimate.SafeDecimalTest do
  use ExUnit.Case, async: true

  alias Estimate.SafeDecimal

  test "rounds like Decimal.round/3 for normal values" do
    assert SafeDecimal.round(Decimal.new("2.675"), 2) == Decimal.new("2.68")
    assert SafeDecimal.round(Decimal.new("-0.005"), 2) == Decimal.new("-0.01")
    assert SafeDecimal.round(Decimal.new("2.5")) == Decimal.new("3")
    assert SafeDecimal.round(Decimal.new("2.5"), 0, :half_even) == Decimal.new("2")
  end

  test "returns an out-of-range value unchanged instead of raising" do
    huge = Decimal.new("1E+40")
    assert_raise Decimal.Error, fn -> Decimal.round(huge, 2) end
    assert SafeDecimal.round(huge, 2) == huge
    assert SafeDecimal.round(huge) == huge
  end
end
