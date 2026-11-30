defmodule Estimate.AI.OpenRouterTest do
  use ExUnit.Case, async: false

  alias Estimate.AI.OpenRouter

  setup do
    if :ets.info(:openrouter_models) != :undefined, do: :ets.delete(:openrouter_models)
    :ok
  end

  defp models_payload do
    %{
      "data" => [
        %{
          "id" => "z/zeta",
          "name" => "Zeta",
          "context_length" => 8,
          "pricing" => %{"prompt" => "1", "completion" => "2"}
        },
        %{"id" => "a/alpha", "name" => "Alpha", "context_length" => 4, "pricing" => %{}}
      ]
    }
  end

  defp stub_models(payload) do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      assert conn.host == "openrouter.ai"
      assert conn.request_path == "/api/v1/models"
      Req.Test.json(conn, payload)
    end)
  end

  defp read_json_body(conn) do
    {:ok, raw, conn} = Plug.Conn.read_body(conn)
    {Jason.decode!(raw), conn}
  end

  test "list_models/0 maps, sorts by name and writes the result to the cache table" do
    stub_models(models_payload())

    expected =
      {:ok,
       [
         %{
           id: "a/alpha",
           name: "Alpha",
           context_length: 4,
           pricing_prompt: nil,
           pricing_completion: nil
         },
         %{
           id: "z/zeta",
           name: "Zeta",
           context_length: 8,
           pricing_prompt: "1",
           pricing_completion: "2"
         }
       ]}

    assert OpenRouter.list_models() == expected

    # the result is written to the cache table
    {:ok, models} = expected
    assert [{:models, ^models, _expires_at}] = :ets.lookup(:openrouter_models, :models)
  end

  test "list_models/0 serves a fresh cache entry without making a request" do
    cached = [
      %{
        id: "c/cached",
        name: "Cached",
        context_length: 1,
        pricing_prompt: nil,
        pricing_completion: nil
      }
    ]

    :ets.new(:openrouter_models, [:set, :public, :named_table])
    :ets.insert(:openrouter_models, {:models, cached, 9_000_000_000_000_000})

    Req.Test.stub(Estimate.HTTP, fn _ -> flunk("cache should have been used") end)
    assert OpenRouter.list_models() == {:ok, cached}
  end

  test "list_models/0 fetch then second call is served from cache (monotonic time may be negative)" do
    stub_models(models_payload())
    assert {:ok, [%{id: "a/alpha"}, %{id: "z/zeta"}] = models} = OpenRouter.list_models()

    Req.Test.stub(Estimate.HTTP, fn _ -> flunk("second call must not hit the network") end)
    assert OpenRouter.list_models() == {:ok, models}
  end

  test "list_models/0 refetches an entry that expired" do
    stale = [
      %{
        id: "s/stale",
        name: "Stale",
        context_length: 1,
        pricing_prompt: nil,
        pricing_completion: nil
      }
    ]

    :ets.new(:openrouter_models, [:set, :public, :named_table])
    :ets.insert(:openrouter_models, {:models, stale, System.monotonic_time(:millisecond) - 1})

    stub_models(models_payload())
    assert {:ok, [%{id: "a/alpha"}, %{id: "z/zeta"}]} = OpenRouter.list_models()
  end

  test "list_models/0 non-200 -> error and nothing cached" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
    end)

    assert OpenRouter.list_models() == {:error, ~s(OpenRouter 500: %{"error" => "boom"})}
    assert :ets.info(:openrouter_models) == :undefined

    # not cached: the next call hits the (now healthy) endpoint
    stub_models(models_payload())
    assert {:ok, [%{id: "a/alpha"}, %{id: "z/zeta"}]} = OpenRouter.list_models()
  end

  test "search_models/1 matches id or name case-insensitively and returns at most 20" do
    pad = fn i -> String.pad_leading("#{i}", 2, "0") end

    data =
      [
        %{"id" => "x/other", "name" => "Plain", "context_length" => 1, "pricing" => %{}},
        %{"id" => "ACME/model", "name" => "Zed", "context_length" => 1, "pricing" => %{}},
        %{"id" => "y/q", "name" => "Has AcMe inside", "context_length" => 1, "pricing" => %{}}
      ] ++
        for i <- 1..25 do
          %{
            "id" => "bulk/m#{i}",
            "name" => "Bulk #{pad.(i)}",
            "context_length" => 1,
            "pricing" => %{}
          }
        end

    stub_models(%{"data" => data})

    # sorted by name: "Has AcMe inside" < "Zed"
    assert {:ok, [%{id: "y/q"}, %{id: "ACME/model"}]} = OpenRouter.search_models("acme")
    assert {:ok, [%{id: "x/other"}]} = OpenRouter.search_models("PLAIN")

    assert {:ok, bulk} = OpenRouter.search_models("bulk")
    assert length(bulk) == 20
    assert Enum.map(bulk, & &1.name) == Enum.map(1..20, &"Bulk #{pad.(&1)}")
  end

  test "get_key_info/1 sends the bearer token and maps usage/limit/limit_remaining/is_free_tier" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      assert conn.host == "openrouter.ai"
      assert conn.request_path == "/api/v1/key"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer sk-test"]

      Req.Test.json(conn, %{
        "data" => %{
          "usage" => 1.5,
          "limit" => 10,
          "limit_remaining" => 8.5,
          "is_free_tier" => false,
          "label" => "ignored"
        }
      })
    end)

    assert OpenRouter.get_key_info("sk-test") ==
             {:ok, %{usage: 1.5, limit: 10, limit_remaining: 8.5, is_free_tier: false}}
  end

  test "get_key_info/1 non-200 -> error" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => "nope"})
    end)

    assert OpenRouter.get_key_info("bad") == {:error, ~s(OpenRouter 401: %{"error" => "nope"})}
  end

  test "enhance_description/5 posts model + system + user messages and returns the trimmed content" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      assert conn.method == "POST"
      assert conn.host == "openrouter.ai"
      assert conn.request_path == "/api/v1/chat/completions"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer sk-test"]

      {body, conn} = read_json_body(conn)
      assert body["model"] == "m1"
      assert Enum.map(body["messages"], & &1["role"]) == ["system", "user"]
      assert Enum.at(body["messages"], 0)["content"] == "be nice"
      assert Enum.at(body["messages"], 1)["content"] == "Item: Login\n\nDescription:\nold text"

      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "  better  "}}]})
    end)

    assert OpenRouter.enhance_description("sk-test", "m1", "be nice", "Login", "old text") ==
             {:ok, "better"}
  end

  test "enhance_description/5 with a nil system prompt uses the default prompt" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      {body, conn} = read_json_body(conn)
      system = Enum.at(body["messages"], 0)

      assert system["role"] == "system"
      assert String.starts_with?(system["content"], "You are a software estimation assistant")
      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "ok"}}]})
    end)

    assert OpenRouter.enhance_description("k", "m1", nil, "N", "D") == {:ok, "ok"}
  end

  test "enhance_description/5 non-200 -> error with status and body" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      conn |> Plug.Conn.put_status(402) |> Req.Test.json(%{"error" => "pay"})
    end)

    assert OpenRouter.enhance_description("k", "m1", nil, "N", "D") ==
             {:error, ~s(OpenRouter returned 402: %{"error" => "pay"})}
  end

  test "enhance_description/5 transport failure -> Request failed" do
    Req.Test.stub(Estimate.HTTP, &Req.Test.transport_error(&1, :timeout))

    assert {:error, "Request failed: " <> reason} =
             OpenRouter.enhance_description("k", "m1", nil, "N", "D")

    assert reason =~ "timeout"
  end
end
