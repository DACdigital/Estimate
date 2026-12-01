defmodule Estimate.EstimationEngine.JsonImport do
  @moduledoc """
  Parses and validates JSON for estimation import.
  """

  alias Estimate.EstimationEngine.{Epic, Estimation, Task}
  alias Estimate.Repo

  # Name limits come from the schemas, so validating here means "can be saved".
  # Descriptions have no schema cap (text columns); this one bounds the input.
  @max_description_length 10_000
  @valid_priorities Task.priorities()
  # a currency code ("EUR"); generous, it is only compared with the organization's codes
  @max_currency_length 255

  @doc """
  Parses a JSON string and validates the estimation structure.
  Returns {:ok, parsed} or {:error, reason}.
  """
  @max_json_size 1_000_000

  def parse_and_validate(json_string) when is_binary(json_string) do
    with :ok <- check_size(json_string),
         {:ok, decoded} <- decode_json(json_string),
         :ok <- validate_epics(decoded),
         :ok <- validate_document_fields(decoded),
         parsed <- normalize(decoded) do
      {:ok, parsed}
    end
  end

  def parse_and_validate(_), do: {:error, "Input must be a JSON string"}

  defp check_size(str) when byte_size(str) > @max_json_size,
    do: {:error, "JSON too large (max #{@max_json_size} bytes)"}

  defp check_size(_str), do: :ok

  defp decode_json(str) do
    case Jason.decode(str) do
      {:ok, data} when is_map(data) -> {:ok, data}
      {:ok, _} -> {:error, "JSON must be an object"}
      {:error, %Jason.DecodeError{} = e} -> {:error, "Invalid JSON: #{Exception.message(e)}"}
    end
  end

  defp validate_epics(%{"epics" => epics}) when is_list(epics) and epics != [] do
    epics
    |> Enum.with_index(1)
    |> Enum.reduce_while(:ok, fn {epic, idx}, :ok ->
      case validate_epic(epic, idx) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp validate_epics(%{"epics" => []}), do: {:error, "Must have at least 1 epic"}
  defp validate_epics(%{"epics" => _}), do: {:error, "\"epics\" must be an array"}
  defp validate_epics(_), do: {:error, "Missing required field \"epics\""}

  defp validate_document_fields(decoded) do
    with :ok <- optional_text(decoded, "estimation", Estimation.max_name_length(), nil),
         :ok <- optional_text(decoded, "currency", @max_currency_length, nil) do
      optional_text(decoded, "description", @max_description_length, nil)
    end
  end

  defp validate_epic(epic, idx) when is_map(epic) do
    owner = "Epic ##{idx}"

    with :ok <- validate_name(epic, Epic.max_name_length(), owner),
         :ok <- optional_text(epic, "description", @max_description_length, owner),
         :ok <- validate_task_list(epic, owner) do
      epic["tasks"]
      |> Enum.with_index(1)
      |> Repo.each_ok(&validate_task(&1, idx))
    end
  end

  defp validate_epic(_, idx), do: {:error, "Epic ##{idx} missing \"name\""}

  defp validate_task_list(%{"tasks" => [_ | _]}, _owner), do: :ok

  defp validate_task_list(%{"tasks" => []}, owner),
    do: {:error, "#{owner} must have at least 1 task"}

  defp validate_task_list(%{"tasks" => _}, owner),
    do: {:error, "#{owner}: \"tasks\" must be an array"}

  defp validate_task_list(_, owner), do: {:error, "#{owner} missing \"tasks\""}

  defp validate_task({task, tidx}, epic_idx) when is_map(task) do
    owner = "Epic ##{epic_idx}, task ##{tidx}"

    with :ok <- validate_name(task, Task.max_name_length(), owner),
         :ok <- optional_text(task, "description", @max_description_length, owner) do
      validate_priority(Map.get(task, "priority"))
    end
  end

  defp validate_task({_, tidx}, epic_idx),
    do: {:error, "Epic ##{epic_idx}, task ##{tidx} missing \"name\""}

  defp validate_priority(nil), do: :ok
  defp validate_priority(priority) when priority in @valid_priorities, do: :ok

  defp validate_priority(priority) do
    shown = if is_binary(priority), do: priority, else: inspect(priority)

    {:error,
     "Invalid priority \"#{shown}\". Must be one of: #{Enum.join(@valid_priorities, ", ")}"}
  end

  # A mandatory, non-blank string name of at most `max` characters.
  defp validate_name(map, max, owner) do
    case Map.fetch(map, "name") do
      :error -> {:error, "#{owner} missing \"name\""}
      {:ok, name} when is_binary(name) -> check_name(name, max, owner)
      {:ok, _} -> {:error, "#{owner}: \"name\" must be a string"}
    end
  end

  defp check_name(name, max, owner) do
    cond do
      String.trim(name) == "" -> {:error, "#{owner}: \"name\" must not be blank"}
      codepoint_length(name) > max -> {:error, "#{owner} name exceeds #{max} characters"}
      true -> :ok
    end
  end

  # An optional string (absent or null allowed) of at most `max` characters. `owner`
  # is the item it belongs to ("Epic #1"), or nil for a field of the document itself.
  defp optional_text(map, key, max, owner) do
    case Map.get(map, key) do
      nil ->
        :ok

      text when is_binary(text) ->
        if codepoint_length(text) > max,
          do: {:error, "#{subject(owner, key)} exceeds #{max} characters"},
          else: :ok

      _ ->
        {:error, not_a_string(owner, key)}
    end
  end

  # Postgres counts code points, as do the changesets' limits.
  defp codepoint_length(text), do: text |> String.to_charlist() |> length()

  defp subject(nil, key), do: "\"#{key}\""
  defp subject(owner, key), do: "#{owner} #{key}"

  defp not_a_string(nil, key), do: "\"#{key}\" must be a string"
  defp not_a_string(owner, key), do: "#{owner}: \"#{key}\" must be a string"

  defp normalize(decoded) do
    %{
      estimation: Map.get(decoded, "estimation"),
      description: Map.get(decoded, "description"),
      currency: Map.get(decoded, "currency"),
      epics:
        Enum.map(decoded["epics"], fn epic ->
          %{
            name: epic["name"],
            description: Map.get(epic, "description"),
            tasks:
              Enum.map(epic["tasks"], fn task ->
                %{
                  name: task["name"],
                  description: Map.get(task, "description"),
                  priority: Map.get(task, "priority", "must")
                }
              end)
          }
        end)
    }
  end

  @doc """
  Returns an LLM prompt that extracts tasks from unstructured text into estimation JSON.
  """
  def agent_prompt do
    schema =
      %{
        "estimation" => "Estimation Name",
        "description" => "Optional description for the estimation",
        "currency" => "EUR",
        "epics" => [
          %{
            "name" => "Epic Name",
            "description" => "Optional epic description",
            "tasks" => [
              %{
                "name" => "Task Name",
                "description" => "Optional task description",
                "priority" => "must"
              }
            ]
          }
        ]
      }
      |> Jason.encode!(pretty: true)

    """
    # Task Extraction Agent Prompt

    ## Role

    You are a project estimation assistant. Your job is to analyze unstructured text and extract actionable tasks, group them into logical epics, and output a structured JSON estimation.

    ## Input

    You will receive:

    1. **A reference JSON schema** (below) that defines the expected output format.
    2. **Unstructured text** — this could be meeting transcripts (e.g. Fireflies export), Slack/Discord chat logs, email threads, handwritten notes, or any freeform project discussion.

    ### Reference Schema

    ```json
    #{schema}
    ```

    **Field rules:**

    - `estimation`: Derive a meaningful name from the project or meeting context. If unclear, use a sensible default.
    - `description`: A brief summary of what the estimation covers, derived from context.
    - `currency`: Include only if a currency is explicitly mentioned in the text. Omit the field otherwise.
    - `epics[].name`: A concise label for a logical grouping of related tasks (e.g. "Frontend Development", "Infrastructure", "Design").
    - `epics[].description`: Optional — include only when the text provides enough context to summarize the epic's scope.
    - `tasks[].name`: A clear, concise action item. Avoid vague language — prefer specifics (e.g. "Implement JWT authentication" over "Do auth stuff").
    - `tasks[].description`: Optional — include when the text contains additional detail, acceptance criteria, or technical notes about the task.
    - `tasks[].priority`: Assign using the MoSCoW method based on context clues in the text:
      - **must** — Explicitly stated as critical, blocking, required, MVP, or non-negotiable.
      - **should** — Important but not blocking; described as "we really need" or "high priority" without being a hard requirement.
      - **could** — Nice-to-have, mentioned as future improvement, stretch goal, or "if we have time".
      - **wont** — Explicitly deferred, rejected, out of scope, or agreed to skip for now.
      - When priority is ambiguous, default to **should**.

    ## Instructions

    1. **Read the entire input text** before extracting anything.
    2. **Identify distinct tasks** — look for action items, feature requests, bug mentions, technical decisions, and deliverables.
    3. **Group tasks into epics** by theme or domain (e.g. frontend, backend, design, infrastructure, testing, documentation). Do not create an epic with only one task unless it is clearly a standalone concern.
    4. **Deduplicate** — if the same task is mentioned multiple times (common in meetings), consolidate into a single entry and merge any extra context into the description.
    5. **Ignore noise** — skip greetings, small talk, off-topic tangents, and anything that is not an actionable work item or project decision.
    6. **Preserve technical specifics** — if the text mentions specific technologies, endpoints, libraries, or constraints, include them in the task description.
    7. **Output only valid JSON** — no markdown fences, no commentary, no preamble. Just the raw JSON object.

    ## Output

    Return a single JSON object matching the reference schema. Nothing else.

    ---

    ## Text to analyze

    ```
    [PASTE YOUR TEXT HERE]
    ```
    """
  end

  @doc """
  Returns the example JSON schema string for download.
  """
  def example_schema do
    %{
      "estimation" => "My Estimation Name (optional)",
      "description" => "Optional description for the estimation",
      "currency" => "EUR (optional — currency code, e.g. EUR, USD, CHF)",
      "epics" => [
        %{
          "name" => "Frontend Development",
          "description" => "Optional epic description",
          "tasks" => [
            %{
              "name" => "Login Page",
              "description" => "Optional task description",
              "priority" => "must (optional — must/should/could/wont, defaults to must)"
            },
            %{
              "name" => "Dashboard",
              "priority" => "should"
            }
          ]
        },
        %{
          "name" => "Backend API",
          "tasks" => [
            %{
              "name" => "Authentication Endpoint",
              "description" => "JWT-based auth",
              "priority" => "must"
            },
            %{
              "name" => "User Management CRUD",
              "priority" => "could"
            }
          ]
        }
      ]
    }
    |> Jason.encode!(pretty: true)
  end
end
