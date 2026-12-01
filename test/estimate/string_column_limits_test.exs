defmodule Estimate.StringColumnLimitsTest do
  # Every user-supplied string that lands in a varchar(255) column is limited to 255
  # characters by its changeset, so an oversized value is a field error and never a
  # Postgrex "value too long" exception. One boundary per field, at context level:
  # 255 characters are stored, 256 are refused with an error on that field.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{Accounts, CRM, EstimationEngine, Organizations, Portfolio}
  alias Estimate.Organizations.Currencies

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    estimation = estimation_fixture(project)
    %{org: org, project: project, estimation: estimation}
  end

  defp text(n), do: String.duplicate("ż", n)
  defp url(n), do: "https://" <> String.duplicate("a", n - 8)
  defp uniq, do: System.unique_integer([:positive])

  # `call` receives a 255- or 256-character value and a unique tag.
  defp assert_limit(field, make_value, call) do
    assert {:ok, _} = call.(make_value.(255), uniq()), "#{field}: 255 characters refused"

    assert {:error, %Ecto.Changeset{} = changeset} = call.(make_value.(256), uniq())
    assert Map.has_key?(errors_on(changeset), field), "#{field}: no field error"
  end

  test "customers.website_url", %{org: org} do
    assert_limit(:website_url, &url/1, fn value, n ->
      CRM.create_customer(org.id, %{"key" => "K#{n}", "name" => "C#{n}", "website_url" => value})
    end)
  end

  test "projects.repository_url", %{project: project} do
    assert_limit(:repository_url, &url/1, fn value, _ ->
      Portfolio.update_project(Portfolio.get_project!(project.id, project.organization_id), %{
        "repository_url" => value
      })
    end)
  end

  test "estimation_roles.name, on create and on update", %{estimation: estimation} do
    assert_limit(:name, &text/1, fn value, n ->
      EstimationEngine.create_role(%{
        "estimation_id" => estimation.id,
        "name" => value,
        "abbreviation" => "R#{rem(n, 1000)}"
      })
    end)

    {:ok, role} =
      EstimationEngine.create_role(%{
        "estimation_id" => estimation.id,
        "name" => "Updatable",
        "abbreviation" => "UPD"
      })

    assert_limit(:name, &text/1, fn value, _ ->
      EstimationEngine.update_role(role, %{"name" => value})
    end)
  end

  test "project_roles.name", %{project: project} do
    assert_limit(:name, &text/1, fn value, n ->
      Portfolio.create_project_role(project.id, %{
        "name" => value,
        "abbreviation" => "P#{rem(n, 1000)}"
      })
    end)
  end

  test "role_templates.name, on create and on update", %{org: org} do
    assert_limit(:name, &text/1, fn value, n ->
      Accounts.create_role_template(org.id, %{
        "name" => value,
        "abbreviation" => "T#{rem(n, 1000)}"
      })
    end)

    {:ok, template} =
      Accounts.create_role_template(org.id, %{"name" => "Updatable", "abbreviation" => "UPT"})

    assert_limit(:name, &text/1, fn value, _ ->
      Accounts.update_role_template(template, %{"name" => value})
    end)
  end

  test "currencies.name and currencies.symbol", %{org: org} do
    code = fn n -> "Q" <> String.slice(Integer.to_string(100 + rem(n, 900)), 0, 2) end

    assert_limit(:name, &text/1, fn value, n ->
      Currencies.create_currency(org.id, %{
        "code" => code.(n),
        "name" => value,
        "symbol" => "q",
        "exchange_rate" => "1.5"
      })
    end)

    assert_limit(:symbol, &text/1, fn value, n ->
      Currencies.create_currency(org.id, %{
        "code" => "S" <> String.slice(Integer.to_string(100 + rem(n, 900)), 0, 2),
        "name" => "Sym",
        "symbol" => value,
        "exchange_rate" => "1.5"
      })
    end)
  end

  test "organizations.openrouter_model", %{org: org} do
    assert_limit(:openrouter_model, &text/1, fn value, _ ->
      Organizations.update_ai_settings(org, %{"openrouter_model" => value})
    end)
  end

  for field <- ~w(smtp_host smtp_username smtp_from_name smtp_from_email)a do
    test "organizations.#{field}", %{org: org} do
      field = unquote(field)

      make =
        if unquote(field) == :smtp_from_email,
          do: fn n -> String.duplicate("a", n - 6) <> "@b.com" end,
          else: &text/1

      assert_limit(field, make, fn value, _ ->
        Organizations.update_smtp_settings(org, %{Atom.to_string(field) => value})
      end)
    end
  end
end
