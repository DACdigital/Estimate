defmodule Estimate.NumericBoundsTest do
  use ExUnit.Case, async: true

  alias Estimate.Accounts.RoleTemplateRate
  alias Estimate.EstimationEngine.{EstimationRole, TaskEstimate}
  alias Estimate.Portfolio.ProjectRole

  @id Ecto.UUID.generate()

  defp errors(changeset, field), do: Keyword.get_values(changeset.errors, field)

  describe "hours" do
    for {name, fun} <- [
          {"TaskEstimate.changeset/2",
           quote(
             do:
               &TaskEstimate.changeset(
                 &1,
                 %{"task_id" => @id, "estimation_role_id" => @id} |> Map.merge(&2)
               )
           )},
          {"TaskEstimate.update_changeset/2", quote(do: &TaskEstimate.update_changeset/2)}
        ] do
      test "#{name} accepts 999999, rejects 1000000 and 1e40" do
        fun = unquote(fun)
        assert errors(fun.(%TaskEstimate{}, %{"hours" => "999999"}), :hours) == []
        assert [_ | _] = errors(fun.(%TaskEstimate{}, %{"hours" => "1000000"}), :hours)
        assert [_ | _] = errors(fun.(%TaskEstimate{}, %{"hours" => "1e40"}), :hours)
      end
    end
  end

  describe "hourly_rate" do
    @role_attrs %{
      "name" => "BE",
      "abbreviation" => "BE",
      "estimation_id" => @id,
      "project_id" => @id
    }

    for {name, fun} <- [
          {"EstimationRole.changeset/2",
           quote(do: &EstimationRole.changeset(%EstimationRole{}, &1))},
          {"EstimationRole.update_changeset/2",
           quote(
             do:
               &EstimationRole.update_changeset(%EstimationRole{name: "x", abbreviation: "x"}, &1)
           )},
          {"ProjectRole.changeset/2", quote(do: &ProjectRole.changeset(%ProjectRole{}, &1))},
          {"RoleTemplateRate.changeset/2",
           quote(
             do:
               &RoleTemplateRate.changeset(
                 %RoleTemplateRate{},
                 Map.merge(&1, %{"role_template_id" => @id, "currency_id" => @id})
               )
           )}
        ] do
      test "#{name} accepts 999999999, rejects 1000000000 and 1e40" do
        fun = unquote(fun)
        attrs = &Map.put(@role_attrs, "hourly_rate", &1)
        assert errors(fun.(attrs.("999999999")), :hourly_rate) == []
        assert [_ | _] = errors(fun.(attrs.("1000000000")), :hourly_rate)
        assert [_ | _] = errors(fun.(attrs.("1e40")), :hourly_rate)
      end
    end
  end
end
