defmodule Estimate.SafeDecimal do
  @moduledoc """
  Total (never-raising) variants of `Decimal` operations for rendering paths.

  `Decimal.round/3` raises `Decimal.Error` when the result needs more digits
  than the context precision (34), e.g. for a stored `1E+40`. Display code must
  degrade instead of crashing the page.
  """

  @doc """
  Like `Decimal.round/3`, but returns `decimal` unchanged when rounding is not
  representable in the context precision.
  """
  @spec round(Decimal.t(), integer(), Decimal.rounding()) :: Decimal.t()
  def round(decimal, places \\ 0, mode \\ :half_up) do
    Decimal.round(decimal, places, mode)
  rescue
    Decimal.Error -> decimal
  end
end
