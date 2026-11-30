defmodule Estimate.DecimalExponentTest do
  # Advisory GHSA-rhv4-8758-jx7v: an unbounded exponent in client text must never
  # become a usable Decimal. Only parse/cast results are inspected here.
  use ExUnit.Case, async: true

  alias Estimate.EstimationEngine.TaskEstimate
  alias EstimateWeb.Format

  @huge "1e1000000000"

  test "Decimal.parse/1 refuses an absurd exponent" do
    assert Decimal.parse(@huge) == :error
  end

  test "Decimal.parse/1 still accepts ordinary values" do
    assert {%Decimal{} = d, ""} = Decimal.parse("1.5e3")
    assert Decimal.equal?(d, 1500)
  end

  test "Format.parse_decimal/1 falls back to 0" do
    assert Decimal.equal?(Format.parse_decimal(@huge), 0)
  end

  test "Format.parse_decimal/2 falls back to the default" do
    assert Format.parse_decimal(@huge, :fallback) == :fallback
  end

  test "an Ecto :decimal cast rejects it" do
    changeset = TaskEstimate.update_changeset(%TaskEstimate{}, %{"hours" => @huge})

    refute changeset.valid?
    assert {"is invalid", _} = changeset.errors[:hours]
    refute Map.has_key?(changeset.changes, :hours)
  end
end
