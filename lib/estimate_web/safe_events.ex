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
  True only when the top stack frame carries an argument list (as a
  `FunctionClauseError` does) and the raw `params` term is one of those
  arguments: a function head failed to match while being handed the client's
  payload.
  """
  @spec unmatched?(Exception.t(), Exception.stacktrace(), term()) :: boolean()
  def unmatched?(%FunctionClauseError{}, [{_mod, _fun, args, _loc} | _], params)
      when is_list(args),
      do: Enum.any?(args, &(&1 === params))

  def unmatched?(_error, _stacktrace, _params), do: false

  @doc false
  @spec recover(Exception.t(), Exception.stacktrace(), module(), term(), term(), term()) ::
          {:noreply, term()}
  def recover(error, stacktrace, module, event, params, socket) do
    if unmatched?(error, stacktrace, params) do
      ignore(module, event, params, socket)
    else
      reraise error, stacktrace
    end
  end

  @doc false
  @spec ignore(module(), term(), term(), term()) :: {:noreply, term()}
  def ignore(module, event, params, socket) do
    Logger.warning(
      "#{inspect(module)} ignored unhandled event #{inspect(event)} (param keys: #{inspect(param_keys(params))})"
    )

    {:noreply, socket}
  end

  defp param_keys(params) when is_map(params), do: params |> Map.keys() |> Enum.sort()
  defp param_keys(_params), do: []
end
