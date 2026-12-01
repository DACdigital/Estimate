defmodule Estimate.CodeNormalisationTest do
  # Codes and abbreviations are trimmed and upper-cased BEFORE the length rule runs, so the
  # rule validates what is stored ("ß" upcases to "SS": 5 characters become 10).
  use Estimate.DataCase, async: true

  import Ecto.Changeset, only: [get_change: 2]

  alias Estimate.Accounts.{Currency, RoleTemplate}
  alias Estimate.Portfolio.ProjectRole

  @id Ecto.UUID.generate()

  defp role_template(abbr),
    do:
      RoleTemplate.changeset(%RoleTemplate{}, %{
        name: "R",
        abbreviation: abbr,
        organization_id: @id
      })

  defp project_role(abbr),
    do: ProjectRole.changeset(%ProjectRole{}, %{name: "R", abbreviation: abbr, project_id: @id})

  defp currency(code),
    do:
      Currency.changeset(%Currency{}, %{
        code: code,
        name: "C",
        symbol: "$",
        organization_id: @id
      })

  for {label, build, long, fits_raw, fits_stored} <- [
        {"RoleTemplate abbreviation", :role_template, "ßßßßß", "ßabc", "SSABC"},
        {"ProjectRole abbreviation", :project_role, "ßßßßß", "ßabc", "SSABC"},
        {"Currency code", :currency, "ßßß", "ßa", "SSA"}
      ] do
    field = if build == :currency, do: :code, else: :abbreviation

    test "#{label}: a value that is too long once upcased is rejected" do
      changeset = unquote(build)(unquote(long))

      refute changeset.valid?
      assert %{unquote(field) => [_]} = errors_on(changeset)
    end

    test "#{label}: a value that fits once upcased is accepted and stored upper-case" do
      changeset = unquote(build)(unquote(fits_raw))

      assert changeset.valid?
      assert get_change(changeset, unquote(field)) == unquote(fits_stored)
    end

    test "#{label}: padded lower-case input is trimmed and upper-cased" do
      changeset = unquote(build)("  ab#{if unquote(build) == :currency, do: "c", else: ""}  ")

      assert changeset.valid?
      expected = if unquote(build) == :currency, do: "ABC", else: "AB"
      assert get_change(changeset, unquote(field)) == expected
    end
  end
end
