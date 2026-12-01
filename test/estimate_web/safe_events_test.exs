defmodule EstimateWeb.SafeEventsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias EstimateWeb.SafeEvents

  # Stand-ins for a handler module: heads that destructure the argument.
  def handler(_socket, %{"id" => id}), do: id
  def inner(%{"id" => id}), do: id
  def outer(socket, params), do: {socket, inner(Map.delete(params, "id") |> Map.put("other", 1))}

  defp raise_fce(fun) do
    fun.()
    flunk("expected a FunctionClauseError")
  rescue
    error in FunctionClauseError -> {error, __STACKTRACE__}
  end

  defp socket, do: %Phoenix.LiveView.Socket{}

  test "unmatched?/3 is true when a head rejects the params map itself" do
    params = %{"nope" => 1}
    {error, stacktrace} = raise_fce(fn -> apply(__MODULE__, :handler, [socket(), params]) end)

    assert SafeEvents.unmatched?(error, stacktrace, params)
  end

  test "unmatched?/3 is false when the failing head is outside the web layer" do
    params = %{"nope" => 1}

    {error, stacktrace} =
      raise_fce(fn -> SafeEventsOutside.handler(socket(), params) end)

    assert [{SafeEventsOutside, :handler, [_, ^params], _} | _] = stacktrace
    refute SafeEvents.unmatched?(error, stacktrace, params)

    assert_raise FunctionClauseError, fn ->
      SafeEvents.recover(error, stacktrace, __MODULE__, "do_it", params, socket())
    end
  end

  test "unmatched?/3 is false for empty params and a non-web frame with a %{} argument" do
    params = %{}

    {error, stacktrace} =
      raise_fce(fn -> SafeEventsOutside.handler(socket(), params) end)

    refute SafeEvents.unmatched?(error, stacktrace, params)
  end

  test "recover/6 logs the failing head" do
    params = %{"nope" => 1}
    {error, stacktrace} = raise_fce(fn -> apply(__MODULE__, :handler, [socket(), params]) end)

    log =
      capture_log(fn ->
        SafeEvents.recover(error, stacktrace, __MODULE__, "do_it", params, socket())
      end)

    assert log =~ "no clause of #{inspect(__MODULE__)}.handler/2 matched"
  end

  test "logged keys are capped and truncated, values never logged" do
    params =
      for(i <- 1..30, into: %{}, do: {"k#{String.pad_leading("#{i}", 2, "0")}", "val-#{i}"})
      |> Map.put(String.duplicate("z", 200), "longval")

    log = capture_log(fn -> SafeEvents.ignore(__MODULE__, "big", params, socket()) end)

    assert log =~ "(31 total)"
    assert log =~ ~s("k01")
    assert log =~ ~s("k20")
    refute log =~ ~s("k21")
    refute log =~ String.duplicate("z", 65)
    refute log =~ "val-"
    refute log =~ "longval"
  end

  test "the logged event name is capped at 64 characters" do
    event = String.duplicate("a", 64) <> String.duplicate("Z", 436)

    log = capture_log(fn -> SafeEvents.ignore(__MODULE__, event, %{}, socket()) end)

    assert log =~ String.duplicate("a", 64)
    refute log =~ "Z"
  end

  test "a non-binary event name does not crash the logger" do
    log = capture_log(fn -> SafeEvents.ignore(__MODULE__, {:odd, 1}, %{}, socket()) end)
    assert log =~ "ignored unhandled event"
  end

  test "unmatched?/3 is false for a mismatch on a term that is not the params" do
    params = %{"id" => 1}
    {error, stacktrace} = raise_fce(fn -> apply(__MODULE__, :outer, [socket(), params]) end)

    refute SafeEvents.unmatched?(error, stacktrace, params)
  end

  test "unmatched?/3 is false when the top frame carries an arity, not args" do
    params = %{"nope" => 1}
    {error, _stacktrace} = raise_fce(fn -> apply(__MODULE__, :handler, [socket(), params]) end)
    [{mod, fun, _args, loc}] = [{__MODULE__, :handler, 2, [file: ~c"x.ex"]}]

    refute SafeEvents.unmatched?(error, [{mod, fun, 2, loc}], params)
    refute SafeEvents.unmatched?(error, [], params)
  end

  test "unmatched?/3 is false for a non FunctionClauseError" do
    params = %{}

    refute SafeEvents.unmatched?(
             %RuntimeError{message: "x"},
             [{__MODULE__, :f, [params], []}],
             params
           )
  end

  test "recover/6 ignores an unmatched event, logging name and keys but no values" do
    params = %{"secret" => "hunter2", "a_key" => "v"}

    {error, stacktrace} =
      raise_fce(fn -> apply(__MODULE__, :handler, [socket(), params]) end)

    log =
      capture_log(fn ->
        assert {:noreply, %Phoenix.LiveView.Socket{}} =
                 SafeEvents.recover(error, stacktrace, __MODULE__, "do_it", params, socket())
      end)

    assert log =~ "do_it"
    assert log =~ ~s(["a_key", "secret"])
    assert log =~ inspect(__MODULE__)
    refute log =~ "hunter2"
  end

  test "recover/6 re-raises any other FunctionClauseError" do
    params = %{"id" => 1}
    {error, stacktrace} = raise_fce(fn -> apply(__MODULE__, :outer, [socket(), params]) end)

    assert_raise FunctionClauseError, fn ->
      SafeEvents.recover(error, stacktrace, __MODULE__, "do_it", params, socket())
    end
  end

  test "ignore/4 tolerates non-map params" do
    log =
      capture_log(fn ->
        assert {:noreply, _} = SafeEvents.ignore(__MODULE__, "x", "str-value", socket())
      end)

    refute log =~ "str-value"
  end

  test "ignore/4 logs non-binary param keys as inspected terms" do
    log = capture_log(fn -> SafeEvents.ignore(__MODULE__, "x", %{atom_key: 1}, socket()) end)

    assert log =~ "keys=[\":atom_key\"]"
  end

  describe "@before_compile hook (modules compiled at runtime so the macro itself runs)" do
    test "wraps a module's own handle_event/3: a head mismatch is ignored, a match still runs" do
      wrapped = Module.concat(EstimateWeb, SafeEventsRuntimeWrapped)

      compile_with_hook(wrapped, """
      def handle_event("known", %{"id" => id}, socket), do: {:reply, id, socket}
      """)

      sock = socket()

      assert {:reply, 7, ^sock} =
               wrapped.handle_event("known", %{"id" => 7}, sock)

      log =
        capture_log(fn ->
          assert {:noreply, ^sock} =
                   wrapped.handle_event("nope", %{a: 1}, sock)
        end)

      assert log =~ "SafeEventsRuntimeWrapped ignored unhandled event \"nope\""
    end

    test "gives a module without handle_event/3 a fallback that ignores every event" do
      bare = Module.concat(EstimateWeb, SafeEventsRuntimeBare)
      compile_with_hook(bare, "")

      sock = socket()

      log =
        capture_log(fn ->
          assert {:noreply, ^sock} =
                   bare.handle_event("any", %{"x" => 1}, sock)
        end)

      assert log =~ "SafeEventsRuntimeBare ignored unhandled event \"any\": no handler"
    end
  end

  defp compile_with_hook(name, body) do
    Code.eval_string("""
    defmodule #{inspect(name)} do
      @behaviour Phoenix.LiveComponent
      @before_compile EstimateWeb.SafeEvents
      #{body}
    end
    """)

    :ok
  end
end
