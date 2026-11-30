defmodule Estimate.EstimationEngine.JsonImportTest do
  use ExUnit.Case, async: true

  alias Estimate.EstimationEngine.JsonImport

  defp validate(term), do: term |> Jason.encode!() |> JsonImport.parse_and_validate()

  defp doc(epics, extra \\ %{}), do: Map.merge(%{"epics" => epics}, extra)
  defp epic(tasks, extra \\ %{}), do: Map.merge(%{"name" => "E", "tasks" => tasks}, extra)
  defp task(extra \\ %{}), do: Map.merge(%{"name" => "T"}, extra)

  describe "not a usable document" do
    test "non-binary input" do
      assert JsonImport.parse_and_validate(nil) == {:error, "Input must be a JSON string"}

      assert JsonImport.parse_and_validate(%{"epics" => []}) ==
               {:error, "Input must be a JSON string"}
    end

    test "malformed JSON names the decoder's complaint" do
      assert {:error, "Invalid JSON: " <> reason} = JsonImport.parse_and_validate("not json")
      assert reason =~ "unexpected byte at position 0"
      assert {:error, "Invalid JSON: " <> _} = JsonImport.parse_and_validate(~s({"epics": [))
    end

    test "valid JSON that is not an object" do
      for json <- ["[]", "42", ~s("text"), "null", "true"] do
        assert JsonImport.parse_and_validate(json) == {:error, "JSON must be an object"}
      end
    end

    test "size cap: exactly 1_000_000 bytes is accepted, one more is refused" do
      base = Jason.encode!(doc([epic([task()])], %{"padding" => ""}))
      pad = 1_000_000 - byte_size(base)

      at_cap =
        Jason.encode!(doc([epic([task()])], %{"padding" => String.duplicate("a", pad)}))

      assert byte_size(at_cap) == 1_000_000
      assert {:ok, %{epics: [_]}} = JsonImport.parse_and_validate(at_cap)

      over =
        Jason.encode!(doc([epic([task()])], %{"padding" => String.duplicate("a", pad + 1)}))

      assert byte_size(over) == 1_000_001

      assert JsonImport.parse_and_validate(over) ==
               {:error, "JSON too large (max 1000000 bytes)"}
    end
  end

  describe "epics" do
    test "missing, empty and non-list" do
      assert validate(%{"estimation" => "x"}) == {:error, ~s(Missing required field "epics")}
      assert validate(%{"epics" => []}) == {:error, "Must have at least 1 epic"}
      assert validate(%{"epics" => "nope"}) == {:error, ~s("epics" must be an array)}
      assert validate(%{"epics" => %{"name" => "E"}}) == {:error, ~s("epics" must be an array)}
      assert validate(%{"epics" => nil}) == {:error, ~s("epics" must be an array)}
    end

    test "an epic without a name (or not an object) is reported by its 1-based index" do
      assert validate(doc([%{"tasks" => [task()]}])) == {:error, ~s(Epic #1 missing "name")}
      assert validate(doc([epic([task()]), "nope"])) == {:error, ~s(Epic #2 missing "name")}
      assert validate(doc([%{}])) == {:error, ~s(Epic #1 missing "name")}
    end

    test "an epic without tasks, with an empty task list, or with a non-list" do
      assert validate(doc([%{"name" => "E"}])) == {:error, ~s(Epic #1 missing "tasks")}
      assert validate(doc([epic([])])) == {:error, "Epic #1 must have at least 1 task"}
      assert validate(doc([epic("x")])) == {:error, ~s(Epic #1: "tasks" must be an array)}

      assert validate(doc([epic([task()]), epic([])])) ==
               {:error, "Epic #2 must have at least 1 task"}
    end

    test "epic name cap is 200 characters, the schema's limit" do
      assert {:ok, _} = validate(doc([epic([task()], %{"name" => String.duplicate("n", 200)})]))

      long = epic([task()], %{"name" => String.duplicate("n", 201)})

      assert validate(doc([epic([task()]), long])) ==
               {:error, "Epic #2 name exceeds 200 characters"}

      # characters, not bytes
      assert {:ok, _} = validate(doc([epic([task()], %{"name" => String.duplicate("ż", 200)})]))

      assert validate(doc([epic([task()], %{"name" => String.duplicate("ż", 201)})])) ==
               {:error, "Epic #1 name exceeds 200 characters"}
    end

    test "a non-string or blank epic name is a name problem, not a tasks problem" do
      for bad <- [123, true, nil, %{"a" => 1}, ["x"]] do
        assert validate(doc([epic([task()], %{"name" => bad})])) ==
                 {:error, ~s(Epic #1: "name" must be a string)}
      end

      assert validate(doc([epic([task()], %{"name" => "   "})])) ==
               {:error, ~s(Epic #1: "name" must not be blank)}
    end

    test "a non-string epic description is refused, null and absent are fine" do
      for bad <- [5, true, ["x"], %{"a" => 1}] do
        assert validate(doc([epic([task()], %{"description" => bad})])) ==
                 {:error, ~s(Epic #1: "description" must be a string)}
      end

      assert {:ok, %{epics: [%{description: nil}]}} =
               validate(doc([epic([task()], %{"description" => nil})]))

      assert {:ok, %{epics: [%{description: nil}]}} = validate(doc([epic([task()])]))
    end

    test "description length cap is 10_000 characters" do
      ok = epic([task()], %{"description" => String.duplicate("d", 10_000)})
      assert {:ok, _} = validate(doc([ok]))

      bad = epic([task()], %{"description" => String.duplicate("d", 10_001)})

      assert validate(doc([bad])) ==
               {:error, "Epic #1 description exceeds 10000 characters"}
    end

    test "lengths count characters, not bytes" do
      # 150 characters = 300 bytes: over 255 as bytes, within every limit as characters
      multibyte = String.duplicate("ż", 150)
      assert byte_size(multibyte) == 300
      assert {:ok, _} = validate(doc([epic([task()], %{"name" => multibyte})]))
      assert {:ok, _} = validate(doc([epic([task(%{"name" => String.duplicate("ż", 255)})])]))
    end

    test "the first problem wins" do
      bad_first = %{"tasks" => [task()]}
      bad_second = epic([])

      assert validate(doc([bad_first, bad_second])) == {:error, ~s(Epic #1 missing "name")}
    end
  end

  describe "tasks" do
    test "a task without a name (or not an object) is reported with epic and task index" do
      assert validate(doc([epic([task(), %{"description" => "x"}])])) ==
               {:error, ~s(Epic #1, task #2 missing "name")}

      assert validate(doc([epic([task()]), epic([task(), task(), "x"])])) ==
               {:error, ~s(Epic #2, task #3 missing "name")}
    end

    test "a non-string or blank task name is a name problem" do
      for bad <- [5, true, nil, ["x"]] do
        assert validate(doc([epic([task(%{"name" => bad})])])) ==
                 {:error, ~s(Epic #1, task #1: "name" must be a string)}
      end

      assert validate(doc([epic([task(), task(%{"name" => ""})])])) ==
               {:error, ~s(Epic #1, task #2: "name" must not be blank)}
    end

    test "name length cap is 255 characters, the column's limit" do
      assert {:ok, _} = validate(doc([epic([task(%{"name" => String.duplicate("n", 255)})])]))

      assert validate(doc([epic([task(%{"name" => String.duplicate("n", 256)})])])) ==
               {:error, "Epic #1, task #1 name exceeds 255 characters"}

      assert {:ok, _} = validate(doc([epic([task(%{"name" => String.duplicate("ż", 255)})])]))

      assert validate(doc([epic([task(%{"name" => String.duplicate("ż", 255 + 1)})])])) ==
               {:error, "Epic #1, task #1 name exceeds 255 characters"}
    end

    test "a non-string task description is refused, null and absent are fine" do
      for bad <- [5, false, ["x"], %{"a" => 1}] do
        assert validate(doc([epic([task(), task(%{"description" => bad})])])) ==
                 {:error, ~s(Epic #1, task #2: "description" must be a string)}
      end

      assert {:ok, %{epics: [%{tasks: [%{description: nil}]}]}} =
               validate(doc([epic([task(%{"description" => nil})])]))
    end

    test "description length cap is 10_000 characters" do
      assert {:ok, _} =
               validate(doc([epic([task(%{"description" => String.duplicate("d", 10_000)})])]))

      long = task(%{"description" => String.duplicate("d", 10_001)})

      assert validate(doc([epic([task(), long])])) ==
               {:error, "Epic #1, task #2 description exceeds 10000 characters"}
    end

    test "priority must be one of must/should/could/wont" do
      for p <- ~w(must should could wont) do
        assert {:ok, %{epics: [%{tasks: [%{priority: ^p}]}]}} =
                 validate(doc([epic([task(%{"priority" => p})])]))
      end

      msg = ~s(Invalid priority "urgent". Must be one of: must, should, could, wont)
      assert validate(doc([epic([task(%{"priority" => "urgent"})])])) == {:error, msg}

      # case-sensitive
      assert validate(doc([epic([task(%{"priority" => "Must"})])])) ==
               {:error, ~s(Invalid priority "Must". Must be one of: must, should, could, wont)}

      assert validate(doc([epic([task(%{"priority" => 5})])])) ==
               {:error, ~s(Invalid priority "5". Must be one of: must, should, could, wont)}

      assert validate(doc([epic([task(%{"priority" => false})])])) ==
               {:error, ~s(Invalid priority "false". Must be one of: must, should, could, wont)}

      assert {:error, "Invalid priority " <> _} =
               validate(doc([epic([task(%{"priority" => %{"a" => 1}})])]))
    end
  end

  describe "document fields" do
    test "estimation name: string or null, at most the schema's 200 characters" do
      with_name = fn name -> validate(doc([epic([task()])], %{"estimation" => name})) end

      assert {:ok, %{estimation: "Shop"}} = with_name.("Shop")
      assert {:ok, %{estimation: nil}} = with_name.(nil)
      assert {:ok, _} = with_name.(String.duplicate("ż", 200))

      assert with_name.(String.duplicate("n", 201)) ==
               {:error, ~s("estimation" exceeds 200 characters)}

      assert with_name.(7) == {:error, ~s("estimation" must be a string)}
    end

    test "currency must be a string or null" do
      with_currency = fn c -> validate(doc([epic([task()])], %{"currency" => c})) end

      for bad <- [123, false, true, [], ["EUR"], %{}, %{"code" => "EUR"}] do
        assert with_currency.(bad) == {:error, ~s("currency" must be a string)}
      end

      assert {:ok, %{currency: "eur"}} = with_currency.("eur")
      assert {:ok, %{currency: nil}} = with_currency.(nil)
    end

    test "document description must be a string or null" do
      with_description = fn d -> validate(doc([epic([task()])], %{"description" => d})) end

      assert with_description.(7) == {:error, ~s("description" must be a string)}

      assert with_description.(String.duplicate("d", 10_001)) ==
               {:error, ~s("description" exceeds 10000 characters)}

      assert {:ok, %{description: nil}} = with_description.(nil)
    end
  end

  describe "normalisation" do
    test "a full document is returned with atom keys, in order, nothing else kept" do
      json = """
      {
        "estimation": "Shop",
        "description": "Web shop",
        "currency": "EUR",
        "ignored": "dropped",
        "epics": [
          {"name": "Front", "description": "UI", "tasks": [
            {"name": "Login", "description": "form", "priority": "should"},
            {"name": "Cart", "priority": "wont"}
          ]},
          {"name": "Back", "tasks": [{"name": "API", "priority": "could"}]}
        ]
      }
      """

      assert JsonImport.parse_and_validate(json) ==
               {:ok,
                %{
                  estimation: "Shop",
                  description: "Web shop",
                  currency: "EUR",
                  epics: [
                    %{
                      name: "Front",
                      description: "UI",
                      tasks: [
                        %{name: "Login", description: "form", priority: "should"},
                        %{name: "Cart", description: nil, priority: "wont"}
                      ]
                    },
                    %{
                      name: "Back",
                      description: nil,
                      tasks: [%{name: "API", description: nil, priority: "could"}]
                    }
                  ]
                }}
    end

    test "optional fields default: estimation/description/currency nil, priority must" do
      assert validate(doc([epic([task()])])) ==
               {:ok,
                %{
                  estimation: nil,
                  description: nil,
                  currency: nil,
                  epics: [
                    %{
                      name: "E",
                      description: nil,
                      tasks: [%{name: "T", description: nil, priority: "must"}]
                    }
                  ]
                }}
    end
  end

  describe "agent prompt and example schema" do
    test "example_schema/0 is JSON with epics and tasks to copy from" do
      decoded = JsonImport.example_schema() |> Jason.decode!()

      assert [%{"name" => "Frontend Development", "tasks" => [_, _]}, %{"name" => "Backend API"}] =
               decoded["epics"]

      assert decoded["estimation"] =~ "optional"
    end

    test "the reference schema embedded in agent_prompt/0 passes the validator" do
      prompt = JsonImport.agent_prompt()
      [_, schema] = Regex.run(~r/```json\n(.*?)\n```/s, prompt)

      assert {:ok, %{estimation: "Estimation Name", currency: "EUR", epics: [epic]}} =
               JsonImport.parse_and_validate(schema)

      assert [%{name: "Task Name", priority: "must"}] = epic.tasks
      assert prompt =~ "[PASTE YOUR TEXT HERE]"
    end
  end
end
