defmodule Estimate.RlsIsolationTest do
  # Row-level security is the second line of defence: when a context function
  # forgets its organization filter, the policy still keeps the rows apart. The
  # rest of the suite mostly runs as the table owner, where policies are not in
  # force, so a policy that is dropped or loosened by a migration would go
  # unnoticed. This module checks every table with RLS against the database
  # itself, with raw SQL and no context functions in between.
  #
  # One row per table is seeded in each of two organizations as the table owner;
  # the tests then assume the estimate_app role, as the application does.
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  # A new table lands in one of these lists or the first two tests fail.
  # Who reads a row of the organization:
  # every member
  @org_wide ~w(currencies customers estimation_template_epics estimation_template_tasks
               estimation_templates role_template_rates role_templates)
  # admins, and members who collaborate on the project
  @project_scoped ~w(epics estimation_roles estimations project_roles projects search_index
                     task_estimates tasks)
  # admins only
  @admin_only ~w(join_requests)
  # the user the row belongs to, in the organization it was issued for
  @personal ~w(mcp_api_keys oauth_codes oauth_tokens)
  # everybody: the policies of other tables look membership up here, and a
  # policy on reads would recurse. Writes are restricted.
  @open_reads ~w(project_collaborators)

  @tables Enum.sort(@org_wide ++ @project_scoped ++ @admin_only ++ @personal ++ @open_reads)

  # Read before an organization is chosen (sign-in, invites, the organization
  # list), so an organization context cannot exist yet.
  @without_rls ~w(invites memberships oauth_clients organizations schema_migrations users
                  users_tokens)

  # Tables whose organization is their parent's; the others have organization_id.
  @parents %{
    "epics" => {"estimation_id", "estimations"},
    "estimation_roles" => {"estimation_id", "estimations"},
    "estimation_template_epics" => {"estimation_template_id", "estimation_templates"},
    "estimation_template_tasks" => {"estimation_template_epic_id", "estimation_template_epics"},
    "project_collaborators" => {"project_id", "projects"},
    "project_roles" => {"project_id", "projects"},
    "role_template_rates" => {"role_template_id", "role_templates"},
    "task_estimates" => {"task_id", "tasks"},
    "tasks" => {"epic_id", "epics"}
  }

  setup do
    a = seed_organization()
    b = seed_organization()
    %{a: a, b: b}
  end

  describe "the lists above" do
    test "name every table that has row-level security, and each has a policy" do
      %{rows: rows} =
        Repo.query!("""
        SELECT c.relname, EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid)
        FROM pg_class c
        WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace
          AND c.relrowsecurity
        ORDER BY c.relname
        """)

      assert rows == Enum.map(@tables, &[&1, true])
    end

    test "name every table that has none" do
      %{rows: rows} =
        Repo.query!("""
        SELECT c.relname FROM pg_class c
        WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace
          AND NOT c.relrowsecurity
        ORDER BY c.relname
        """)

      assert List.flatten(rows) == @without_rls
    end
  end

  describe "rows of an organization are read by" do
    test "its owner: all", %{a: a} do
      act_as(a.org, a.owner)
      assert readable(a) == @tables
    end

    test "another admin: all but the owner's keys and tokens", %{a: a} do
      admin = member(a.org, "admin")
      act_as(a.org, admin)
      assert readable(a) == @tables -- @personal
    end

    test "a member on the project: organization-wide and project data", %{a: a} do
      viewer = member(a.org, "member")
      insert("project_collaborators", project_id: a.rows["projects"], user_id: viewer.id)
      act_as(a.org, viewer)
      assert readable(a) == Enum.sort(@org_wide ++ @project_scoped ++ @open_reads)
    end

    test "a member who is not on the project: organization-wide data only", %{a: a} do
      act_as(a.org, member(a.org, "member"))
      assert readable(a) == Enum.sort(@org_wide ++ @open_reads)
    end

    test "the owner of another organization: nothing", %{a: a, b: b} do
      act_as(b.org, b.owner)
      assert readable(a) == @open_reads
      assert readable(b) == @tables
    end

    test "its own owner while working in another organization: nothing", %{a: a, b: b} do
      membership_fixture(a.owner, b.org, "admin")
      act_as(b.org, a.owner)
      assert readable(a) == @open_reads
    end

    test "a connection with no organization and user set: nothing", %{a: a} do
      Repo.assume_app_role()
      assert readable(a) == @open_reads
    end
  end

  describe "the owner of another organization cannot write to" do
    for table <- @tables do
      test table, %{a: a, b: b} do
        table = unquote(table)
        {parent_column, foreign_parent} = parent(table, a)
        foreign_id = a.rows[table]
        own_id = b.rows[table]
        foreign_row = row(table, foreign_id)

        act_as(b.org, b.owner)

        # The statements are sound: the same update reaches the owner's own row.
        assert update(table, own_id, "id", own_id) == 1

        assert update(table, foreign_id, "id", foreign_id) == 0
        assert Repo.query!("DELETE FROM #{table} WHERE id = $1", [dump(foreign_id)]).num_rows == 0

        # Moving an own row over, and creating one there.
        assert refused?(fn -> update(table, own_id, parent_column, foreign_parent) end)

        assert refused?(fn ->
                 insert_row(table, Map.put(foreign_row, "id", Ecto.UUID.generate()))
               end)

        Repo.without_rls(fn -> assert row(table, foreign_id) == foreign_row end)
      end
    end
  end

  defp act_as(org, user), do: setup_rls(org.id, user.id)

  defp member(org, role) do
    user = user_fixture()
    membership_fixture(user, org, role)
    user
  end

  defp readable(%{rows: rows}) do
    for table <- @tables, row(table, Map.fetch!(rows, table)), do: table
  end

  defp parent(table, %{org: org, rows: rows}) do
    case @parents do
      %{^table => {column, parent}} -> {column, Map.fetch!(rows, parent)}
      _ -> {"organization_id", org.id}
    end
  end

  # SQLSTATE 42501. A constraint error would mean the policy let the row in.
  defp refused?(fun) do
    fun.()
    false
  rescue
    error in Postgrex.Error -> error.postgres.code == :insufficient_privilege
  end

  defp row(table, id) do
    case Repo.query!("SELECT to_jsonb(t) FROM #{table} t WHERE id = $1", [dump(id)]).rows do
      [[row]] -> row
      [] -> nil
    end
  end

  defp insert_row(table, row) do
    Repo.query!("INSERT INTO #{table} SELECT * FROM jsonb_populate_record(NULL::#{table}, $1)", [
      row
    ])
  end

  defp update(table, id, column, value) do
    Repo.query!("UPDATE #{table} SET #{column} = $1 WHERE id = $2", [dump(value), dump(id)]).num_rows
  end

  defp dump(id), do: Ecto.UUID.dump!(id)

  # Returns the owner, the organization and the id of its row in every table.
  defp seed_organization do
    %{user: owner, organization: org} = user_with_organization_fixture()
    n = System.unique_integer([:positive])

    customer = insert("customers", name: "C", key: "C#{n}", organization_id: org.id)
    currency = insert("currencies", name: "T", code: "T#{n}", organization_id: org.id)
    project = insert("projects", name: "P", customer_id: customer, organization_id: org.id)
    collaborator = insert("project_collaborators", project_id: project, user_id: owner.id)
    project_role = insert("project_roles", name: "Dev", abbreviation: "D", project_id: project)
    estimation = insert("estimations", name: "E", project_id: project, organization_id: org.id)

    estimation_role =
      insert("estimation_roles", name: "Dev", abbreviation: "D", estimation_id: estimation)

    epic = insert("epics", name: "E", estimation_id: estimation)
    task = insert("tasks", name: "T", epic_id: epic)
    task_estimate = insert("task_estimates", task_id: task, estimation_role_id: estimation_role)

    template = insert("estimation_templates", name: "T", organization_id: org.id)

    template_epic =
      insert("estimation_template_epics", name: "E", estimation_template_id: template)

    template_task =
      insert("estimation_template_tasks", name: "T", estimation_template_epic_id: template_epic)

    role_template =
      insert("role_templates", name: "R#{n}", abbreviation: "R#{n}", organization_id: org.id)

    rate =
      insert("role_template_rates", role_template_id: role_template, currency_id: currency)

    search_entry =
      insert("search_index",
        organization_id: org.id,
        project_id: project,
        searchable_type: "estimation",
        searchable_id: estimation,
        title: "E",
        content: "E"
      )

    join_request = insert("join_requests", user_id: user_fixture().id, organization_id: org.id)

    api_key =
      insert("mcp_api_keys",
        key_hash: secret(),
        key_prefix: "est",
        user_id: owner.id,
        organization_id: org.id
      )

    client = insert("oauth_clients", name: "Client", redirect_uris: ["https://client.test"])
    in_an_hour = NaiveDateTime.add(now(), 3600)

    code =
      insert("oauth_codes",
        code_hash: secret(),
        redirect_uri: "https://client.test",
        code_challenge: "c",
        resource: "r",
        expires_at: in_an_hour,
        client_id: client,
        user_id: owner.id,
        organization_id: org.id
      )

    token =
      insert("oauth_tokens",
        access_token_hash: secret(),
        refresh_token_hash: secret(),
        family_id: Ecto.UUID.generate(),
        access_expires_at: in_an_hour,
        refresh_expires_at: in_an_hour,
        client_id: client,
        user_id: owner.id,
        organization_id: org.id
      )

    rows = %{
      "currencies" => currency,
      "customers" => customer,
      "epics" => epic,
      "estimation_roles" => estimation_role,
      "estimation_template_epics" => template_epic,
      "estimation_template_tasks" => template_task,
      "estimation_templates" => template,
      "estimations" => estimation,
      "join_requests" => join_request,
      "mcp_api_keys" => api_key,
      "oauth_codes" => code,
      "oauth_tokens" => token,
      "project_collaborators" => collaborator,
      "project_roles" => project_role,
      "projects" => project,
      "role_template_rates" => rate,
      "role_templates" => role_template,
      "search_index" => search_entry,
      "task_estimates" => task_estimate,
      "tasks" => task
    }

    %{org: org, owner: owner, rows: rows}
  end

  # Schemaless, so that no context function or changeset stands in between.
  defp insert(table, values) do
    id = Ecto.UUID.generate()

    values =
      for {column, value} <- values do
        if column == :id or String.ends_with?(to_string(column), "_id"),
          do: {column, dump(value)},
          else: {column, value}
      end

    row = [id: dump(id), inserted_at: now(), updated_at: now()] ++ values
    {1, _} = Repo.insert_all(table, [row])
    id
  end

  defp now, do: NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
  defp secret, do: :crypto.strong_rand_bytes(32)
end
