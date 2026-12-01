defmodule Estimate.CodepointLimitsTest do
  # Postgres varchar(n) counts CODE POINTS. Text with combining marks has fewer
  # graphemes than code points, so a grapheme-counted limit lets it through to a
  # "value too long" exception. Every limit that guards a column counts code points.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.Accounts.Invite
  alias Estimate.{CRM, EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.{Epic, JsonImport}
  alias Estimate.Search.SearchIndex

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    %{org: org, owner: owner, project: project, estimation: estimation_fixture(project)}
  end

  # "á" as a + combining acute: ONE grapheme, TWO code points.
  defp nfd(graphemes), do: String.duplicate("á", graphemes)
  defp cps(text), do: text |> String.to_charlist() |> length()

  # exactly n code points, as few graphemes as possible
  defp exactly(n) when rem(n, 2) == 0, do: nfd(div(n, 2))
  defp exactly(n), do: nfd(div(n, 2)) <> "a"

  test "the helper values are what the tests claim" do
    assert {String.length(nfd(150)), cps(nfd(150))} == {150, 300}
    assert cps(exactly(255)) == 255
    assert String.length(exactly(255)) < 255
  end

  test "validate_column_length: website_url counts code points", %{org: org} do
    url = fn cp -> "https://" <> exactly(cp - 8) end
    attrs = fn value, n -> %{"key" => "K#{n}", "name" => "C#{n}", "website_url" => value} end

    # 208 graphemes, 408 code points
    assert {:error, changeset} = CRM.create_customer(org.id, attrs.("https://" <> nfd(200), 1))
    assert %{website_url: [_]} = errors_on(changeset)

    assert {:error, changeset} = CRM.create_customer(org.id, attrs.(url.(256), 2))
    assert %{website_url: [_]} = errors_on(changeset)

    assert {:ok, customer} = CRM.create_customer(org.id, attrs.(url.(255), 3))
    assert cps(customer.website_url) == 255
  end

  test "validate_name: a 200-limit name counts code points", %{org: org} do
    # 150 graphemes (within 200), 300 code points
    assert {:error, changeset} = CRM.create_customer(org.id, %{"key" => "NA", "name" => nfd(150)})
    assert %{name: [_]} = errors_on(changeset)

    assert {:error, changeset} =
             CRM.create_customer(org.id, %{"key" => "NB", "name" => exactly(201)})

    assert %{name: [_]} = errors_on(changeset)

    assert {:ok, customer} = CRM.create_customer(org.id, %{"key" => "NC", "name" => exactly(200)})
    assert cps(customer.name) == 200
  end

  test "the epic and project name limits count code points too", %{
    project: project,
    estimation: estimation
  } do
    assert {:error, changeset} =
             EstimationEngine.create_epic(%{
               "name" => nfd(150),
               "estimation_id" => estimation.id
             })

    assert %{name: [_]} = errors_on(changeset)

    assert {:error, changeset} =
             Portfolio.update_project(
               Portfolio.get_project!(project.id, project.organization_id),
               %{"name" => nfd(150)}
             )

    assert %{name: [_]} = errors_on(changeset)
  end

  test "task name: 255 code points are stored, more are a field error", %{estimation: estimation} do
    epic = epic_fixture(estimation)

    # 130 graphemes, 260 code points
    assert {:error, changeset} =
             EstimationEngine.create_task(%{"name" => nfd(130), "epic_id" => epic.id})

    assert %{name: [_]} = errors_on(changeset)

    assert {:ok, task} =
             EstimationEngine.create_task(%{"name" => exactly(255), "epic_id" => epic.id})

    assert cps(task.name) == 255
  end

  test "estimation role name (column_length) and abbreviation count code points", %{
    estimation: estimation
  } do
    attrs = fn name, abbr ->
      %{"estimation_id" => estimation.id, "name" => name, "abbreviation" => abbr}
    end

    # 150 graphemes, 300 code points
    assert {:error, changeset} = EstimationEngine.create_role(attrs.(nfd(150), "N1"))
    assert %{name: [_]} = errors_on(changeset)

    # 3 graphemes, 6 code points: over the abbreviation limit of 5
    assert {:error, changeset} = EstimationEngine.create_role(attrs.("Ok", nfd(3)))
    assert %{abbreviation: [_]} = errors_on(changeset)
  end

  test "JsonImport counts code points with the schemas' limits, so valid documents save",
       %{estimation: estimation} do
    doc = fn epic_name, task_name ->
      Jason.encode!(%{
        "epics" => [%{"name" => epic_name, "tasks" => [%{"name" => task_name}]}]
      })
    end

    assert {:error, "Epic #1 name exceeds 200 characters"} =
             JsonImport.parse_and_validate(doc.(nfd(150), "T"))

    assert {:error, "Epic #1, task #1 name exceeds 255 characters"} =
             JsonImport.parse_and_validate(doc.("E", nfd(130)))

    assert {:error, ~s("estimation" exceeds 200 characters)} =
             JsonImport.parse_and_validate(
               Jason.encode!(%{
                 "estimation" => nfd(150),
                 "epics" => [%{"name" => "E", "tasks" => [%{"name" => "T"}]}]
               })
             )

    # what validates saves
    assert {:ok, parsed} = JsonImport.parse_and_validate(doc.(exactly(200), exactly(255)))

    attrs = %{
      "name" => "Imported",
      "project_id" => estimation.project_id,
      "organization_id" => estimation.organization_id
    }

    assert {:ok, imported} = EstimationEngine.create_estimation_from_json(attrs, parsed, [])
    assert [%Epic{} = epic] = Repo.all(from(e in Epic, where: e.estimation_id == ^imported.id))
    assert cps(epic.name) == 200
  end

  test "index title and subtitle are cut to 255 code points, never raising", %{
    org: org,
    owner: owner
  } do
    # each name: 100 graphemes = 200 code points; subtitle "C / P" = 403 code points
    # x + combining acute has no precomposed form, so NFC leaves it at 2 code points
    stubborn = String.duplicate("x\u0301", 100)
    customer = customer_fixture(org, %{"name" => stubborn})
    project = project_fixture(customer, owner, %{"name" => stubborn})
    estimation = estimation_fixture(project, %{name: "Decomposed plan"})

    row = Repo.get_by!(SearchIndex, searchable_type: "estimation", searchable_id: estimation.id)
    assert cps(row.subtitle) <= 255
    assert cps(row.subtitle) > 250
    # no dangling combining mark at the cut
    refute String.match?(String.last(row.subtitle), ~r/^\p{M}+$/u)
    assert String.valid?(row.subtitle)

    # an over-long title is cut the same way
    assert {:ok, _} =
             Search.index_estimation(%{
               Repo.get!(EstimationEngine.Estimation, estimation.id)
               | name: nfd(200),
                 project: Repo.preload(project, :customer)
             })

    row = Repo.get_by!(SearchIndex, searchable_type: "estimation", searchable_id: estimation.id)
    assert cps(row.title) <= 255
  end

  test "invite e-mail is limited to 160 code points like users.email", %{org: org, owner: owner} do
    attrs = fn email ->
      %{email: email, role: "member", organization_id: org.id, invited_by_id: owner.id}
    end

    # 100 graphemes before the @, 200 code points
    assert %{email: [_]} =
             errors_on(Invite.changeset(%Invite{}, attrs.(nfd(100) <> "@example.com")))

    long = String.duplicate("a", 161 - 6) <> "@a.com"
    assert cps(long) == 161
    assert %{email: [_]} = errors_on(Invite.changeset(%Invite{}, attrs.(long)))

    ok = String.duplicate("a", 160 - 6) <> "@a.com"
    assert cps(ok) == 160
    assert Invite.changeset(%Invite{}, attrs.(ok)).valid?
  end
end
