defmodule Estimate.SearchTest do
  use Estimate.DataCase

  alias Estimate.Search

  @fake_scope %{
    org_id: "00000000-0000-0000-0000-000000000000",
    user_id: "00000000-0000-0000-0000-000000000001",
    role: "owner"
  }

  describe "prepare_ts_query (via search/3)" do
    test "handles special characters without crashing" do
      # Should not raise, should return empty results
      assert Search.search(@fake_scope, "test'query") == []
      assert Search.search(@fake_scope, "hello!world") == []
      assert Search.search(@fake_scope, "(parens)") == []
      assert Search.search(@fake_scope, "foo:bar") == []
    end

    test "returns empty for short queries" do
      assert Search.search(@fake_scope, "a") == []
    end
  end
end
