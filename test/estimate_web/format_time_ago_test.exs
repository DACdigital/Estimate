defmodule EstimateWeb.FormatTimeAgoTest do
  use ExUnit.Case, async: true

  alias EstimateWeb.Format

  @now ~U[2026-12-02 12:00:00Z]

  defp ago(seconds), do: Format.time_ago(DateTime.add(@now, -seconds), @now)

  test "just now under a minute, and for a time slightly in the future" do
    assert ago(0) == "just now"
    assert ago(59) == "just now"
    assert ago(-30) == "just now"
  end

  test "minutes, hours" do
    assert ago(60) == "1 min ago"
    assert ago(59 * 60 + 59) == "59 min ago"
    assert ago(3600) == "1 h ago"
    assert ago(23 * 3600 + 3599) == "23 h ago"
  end

  test "yesterday from 24 h, days from 48 h, the date from 7 days" do
    assert ago(86_400) == "yesterday"
    assert ago(2 * 86_400 - 1) == "yesterday"
    assert ago(2 * 86_400) == "2 days ago"
    assert ago(7 * 86_400 - 1) == "6 days ago"
    assert ago(7 * 86_400) == "Nov 25, 2026"
  end
end
