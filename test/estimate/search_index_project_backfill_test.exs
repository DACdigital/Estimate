defmodule Estimate.SearchIndexProjectBackfillTest do
  # The backfill and cleanup are the migration's own SQL (loaded from the
  # migration file), run against old-shape rows inside the sandbox transaction.
  # async: false — the test drops the CHECK and FK constraints (ACCESS EXCLUSIVE
  # lock on search_index until rollback), which would block concurrent tests.
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.Search.SearchIndex

  # Bound at runtime: migration modules are not part of the compiled app.
  @migration Estimate.Repo.Migrations.SearchIndexProjectAccess

  setup_all do
    unless Code.ensure_loaded?(@migration) do
      [path] = Path.wildcard("priv/repo/migrations/*_search_index_project_access.exs")
      Code.compile_file(path)
    end

    %{migration: @migration}
  end

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org)
    project = project_fixture(customer, owner)
    estimation = estimation_fixture(project)

    %{org: org, customer: customer, project: project, estimation: estimation}
  end

  defp project_ids(org) do
    from(s in SearchIndex,
      where: s.organization_id == ^org.id,
      select: {s.searchable_type, s.searchable_id, s.project_id}
    )
    |> Repo.all()
    |> MapSet.new()
  end

  # Rows as they were before the migration: no project_id (project id only in
  # path_ids), no CHECK constraint, no foreign key.
  defp to_old_shape!(org) do
    Repo.query!("ALTER TABLE search_index DROP CONSTRAINT search_index_project_scoped")
    Repo.query!("ALTER TABLE search_index DROP CONSTRAINT search_index_project_id_fkey")

    Repo.query!("UPDATE search_index SET project_id = NULL WHERE organization_id = $1", [
      Ecto.UUID.dump!(org.id)
    ])
  end

  defp set_path_ids!(type, id, path_ids) do
    Repo.query!(
      "UPDATE search_index SET path_ids = $1 WHERE searchable_type = $2 AND searchable_id = $3",
      [path_ids, type, Ecto.UUID.dump!(id)]
    )
  end

  defp migrate_rows!(migration) do
    Repo.query!(migration.backfill_sql())
    Repo.query!(migration.delete_unscoped_sql())
    Repo.query!(migration.delete_orphans_sql())
  end

  test "backfill sets project_id from path_ids on project and estimation rows only", ctx do
    to_old_shape!(ctx.org)

    assert project_ids(ctx.org) ==
             MapSet.new([
               {"customer", ctx.customer.id, nil},
               {"project", ctx.project.id, nil},
               {"estimation", ctx.estimation.id, nil}
             ])

    migrate_rows!(ctx.migration)

    assert project_ids(ctx.org) ==
             MapSet.new([
               {"customer", ctx.customer.id, nil},
               {"project", ctx.project.id, ctx.project.id},
               {"estimation", ctx.estimation.id, ctx.project.id}
             ])
  end

  test "a row that cannot be backfilled is deleted instead of blocking the migration", ctx do
    to_old_shape!(ctx.org)
    set_path_ids!("project", ctx.project.id, %{})

    migrate_rows!(ctx.migration)

    assert project_ids(ctx.org) ==
             MapSet.new([
               {"customer", ctx.customer.id, nil},
               {"estimation", ctx.estimation.id, ctx.project.id}
             ])
  end

  test "a row whose project no longer exists is deleted before the foreign key is added", ctx do
    to_old_shape!(ctx.org)
    set_path_ids!("estimation", ctx.estimation.id, %{"project_id" => Ecto.UUID.generate()})

    migrate_rows!(ctx.migration)

    assert project_ids(ctx.org) ==
             MapSet.new([
               {"customer", ctx.customer.id, nil},
               {"project", ctx.project.id, ctx.project.id}
             ])
  end

  test "the CHECK constraint and the changeset refuse an unscoped project row", ctx do
    attrs = %{
      organization_id: ctx.org.id,
      searchable_type: "project",
      searchable_id: Ecto.UUID.generate(),
      title: "Unscoped",
      content: "Unscoped"
    }

    changeset = SearchIndex.changeset(%SearchIndex{}, attrs)
    assert %{project_id: ["can't be blank"]} = errors_on(changeset)

    now = DateTime.truncate(DateTime.utc_now(), :second)
    raw = Map.merge(attrs, %{inserted_at: now, updated_at: now})

    error =
      assert_raise Postgrex.Error, fn -> Repo.insert_all(SearchIndex, [raw]) end

    assert error.postgres.constraint == "search_index_project_scoped"
  end

  test "the foreign key refuses a row for a project that does not exist", ctx do
    attrs = %{
      organization_id: ctx.org.id,
      searchable_type: "project",
      searchable_id: Ecto.UUID.generate(),
      project_id: Ecto.UUID.generate(),
      title: "Ghost",
      content: "Ghost"
    }

    assert {:error, changeset} = Repo.insert(SearchIndex.changeset(%SearchIndex{}, attrs))
    assert %{project_id: ["does not exist"]} = errors_on(changeset)
  end
end
