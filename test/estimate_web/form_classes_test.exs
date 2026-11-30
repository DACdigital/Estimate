defmodule EstimateWeb.FormClassesTest do
  # `use EstimateWeb.FormClasses` hands a module the two shared form class strings as
  # module attributes (the estimator modals and the new-estimation modal use it).
  use ExUnit.Case, async: true

  test "use injects @label_class and @input_class with the shared form styling" do
    {:module, mod, _bin, _} =
      Module.create(
        EstimateWeb.FormClassesProbe,
        quote do
          use EstimateWeb.FormClasses

          def label, do: @label_class
          def input, do: @input_class
        end,
        Macro.Env.location(__ENV__)
      )

    assert mod.label() == "block text-xs font-medium text-base-content/60 mb-1.5"
    assert mod.input() == "w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm"

    :code.purge(mod)
    :code.delete(mod)
  end
end
