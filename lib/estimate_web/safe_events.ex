defmodule EstimateWeb.SafeEvents do
  @moduledoc """
  Keeps a malformed or unknown client event from crashing a LiveView or
  LiveComponent.

  `use EstimateWeb, :live_view` / `:live_component` register this module as a
  `@before_compile` hook. It wraps the module's own `handle_event/3` so a
  `FunctionClauseError` caused by "a function head did not match the client's
  payload" is logged and ignored (`{:noreply, socket}`). Modules without any
  `handle_event/3` get a fallback that ignores every event.

  Only that one failure shape is swallowed (see `unmatched?/3`). A
  `FunctionClauseError` deeper in the call tree, or any other exception, is a
  genuine bug and is re-raised with its original stacktrace.

  Attached lifecycle hooks (`attach_hook/4` with `:handle_event`) run before
  the LiveView's `handle_event/3` and are outside this wrapper.

  Only the event name and the sorted param keys are logged, never values.
  """

  require Logger

  @max_keys 20
  @max_key_length 64
  @max_event_length 64

  defmacro __before_compile__(env) do
    if Module.defines?(env.module, {:handle_event, 3}) do
      quote do
        defoverridable handle_event: 3

        @impl true
        def handle_event(event, params, socket) do
          super(event, params, socket)
        rescue
          error in FunctionClauseError ->
            EstimateWeb.SafeEvents.recover(
              error,
              __STACKTRACE__,
              __MODULE__,
              event,
              params,
              socket
            )
        end
      end
    else
      quote do
        @impl true
        def handle_event(event, params, socket),
          do: EstimateWeb.SafeEvents.ignore(__MODULE__, event, params, socket)
      end
    end
  end

  @doc """
  True only when the top stack frame is in the web layer (`EstimateWeb.*`),
  carries an argument list (as a `FunctionClauseError` does) and the raw
  `params` term is one of those arguments: a web-layer function head failed to
  match while being handed the client's payload. A mismatch inside a domain
  context (`Estimate.*`) or any other module stays loud.
  """
  @spec unmatched?(Exception.t(), Exception.stacktrace(), term()) :: boolean()
  def unmatched?(%FunctionClauseError{}, [{mod, _fun, args, _loc} | _], params)
      when is_atom(mod) and is_list(args),
      do: web_module?(mod) and Enum.any?(args, &(&1 === params))

  def unmatched?(_error, _stacktrace, _params), do: false

  @doc false
  @spec recover(Exception.t(), Exception.stacktrace(), module(), term(), term(), term()) ::
          {:noreply, term()}
  def recover(error, stacktrace, module, event, params, socket) do
    if unmatched?(error, stacktrace, params) do
      [{mod, fun, args, _loc} | _] = stacktrace
      head = Exception.format_mfa(mod, readable_fun(fun), length(args))
      warn(module, event, params, "no clause of #{head} matched")
      {:noreply, socket}
    else
      reraise error, stacktrace
    end
  end

  @doc false
  @spec ignore(module(), term(), term(), term()) :: {:noreply, term()}
  def ignore(module, event, params, socket) do
    warn(module, event, params, "no handler")
    {:noreply, socket}
  end

  defp warn(module, event, params, reason) do
    Logger.warning(
      "#{inspect(module)} ignored unhandled event #{format_event(event)}: #{reason} (#{format_keys(params)})"
    )
  end

  # `defoverridable` renames the wrapped clause, so the failing frame of the
  # view's own handle_event/3 reads `:"handle_event (overridable 1)"`.
  defp readable_fun(fun) do
    if String.starts_with?(Atom.to_string(fun), "handle_event (overridable"),
      do: :handle_event,
      else: fun
  end

  # Total: an event is a binary in practice, but never let the logger crash.
  defp format_event(event) when is_binary(event),
    do: event |> String.slice(0, @max_event_length) |> inspect()

  defp format_event(event), do: event |> inspect() |> String.slice(0, @max_event_length)

  # Module.split/1 raises on Erlang module atoms, so match on the name instead.
  defp web_module?(mod), do: String.starts_with?(Atom.to_string(mod), "Elixir.EstimateWeb.")

  # Keys only, never values: first @max_keys sorted, each cut to @max_key_length.
  defp format_keys(params) when is_map(params) do
    keys = params |> Map.keys() |> Enum.sort()
    shown = keys |> Enum.take(@max_keys) |> Enum.map(&truncate_key/1)
    total = length(keys)

    if total > @max_keys,
      do: "keys=#{inspect(shown)} (#{total} total)",
      else: "keys=#{inspect(shown)}"
  end

  defp format_keys(_params), do: "keys=[]"

  defp truncate_key(key) when is_binary(key), do: String.slice(key, 0, @max_key_length)
  defp truncate_key(key), do: key |> inspect() |> String.slice(0, @max_key_length)
end
