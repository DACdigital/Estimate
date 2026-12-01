defmodule Estimate.Search do
  @moduledoc """
  Full-text search context using PostgreSQL tsvector + pg_trgm.
  """

  import Ecto.Query
  alias Estimate.Accounts.Membership
  alias Estimate.Portfolio.ProjectCollaborator
  alias Estimate.Repo
  alias Estimate.Search.SearchIndex

  @min_query_length 2
  @max_query_length 200
  @default_limit 8
  @column_max 255

  @doc """
  Searches the indexed entities the caller may see in their organization.

  `scope` is `%{org_id: _, user_id: _, role: _}` (the membership role). Customers
  are visible to every member; projects and estimations only to organization
  admins and the project's collaborators — the same rule as the `search_index`
  SELECT policy, applied here as well so the query is correct on any connection.

  Returns list of results with type, id, title, subtitle, path_ids, and rank.
  """
  def search(%{org_id: org_id, user_id: user_id} = scope, query, opts \\ [])
      when is_binary(org_id) and is_binary(user_id) do
    Repo.ensure_org_context(fn ->
      query = query |> clean_query() |> String.trim() |> String.slice(0, @max_query_length)

      if String.length(query) < @min_query_length do
        []
      else
        limit = Keyword.get(opts, :limit, @default_limit)
        types = Keyword.get(opts, :types, nil)

        case prepare_ts_query(query) do
          nil -> []
          ts_query -> run_search(scope, query, ts_query, limit, types)
        end
      end
    end)
  end

  defp run_search(%{org_id: org_id, user_id: user_id, role: role}, query, ts_query, limit, types) do
    base_query =
      from(s in SearchIndex,
        where: s.organization_id == ^org_id,
        select: %{
          type: s.searchable_type,
          id: s.searchable_id,
          title: s.title,
          subtitle: s.subtitle,
          path_ids: s.path_ids,
          # Combined ranking: ts_rank for relevance + similarity for typo tolerance
          rank:
            fragment(
              "ts_rank(search_vector, to_tsquery('english', ?)) + similarity(content, ?) AS rank",
              ^ts_query,
              ^query
            )
        },
        where:
          fragment(
            "search_vector @@ to_tsquery('english', ?) OR similarity(content, ?) > 0.1",
            ^ts_query,
            ^query
          ),
        order_by: [desc: fragment("rank")],
        limit: ^limit
      )

    base_query
    |> scope_to_project_access(user_id, role)
    |> maybe_filter_types(types)
    |> Repo.all()
  end

  defp scope_to_project_access(query, user_id, role) do
    if role in Membership.admin_roles() do
      query
    else
      collaborated =
        from(pc in ProjectCollaborator, where: pc.user_id == ^user_id, select: pc.project_id)

      from(s in query, where: is_nil(s.project_id) or s.project_id in subquery(collaborated))
    end
  end

  defp maybe_filter_types(query, nil), do: query
  defp maybe_filter_types(query, []), do: query

  defp maybe_filter_types(query, types) when is_list(types) do
    from(s in query, where: s.searchable_type in ^types)
  end

  # Control characters (NUL is rejected by Postgres in text) become spaces, and the
  # text is NFC-normalised so a decomposed query ("o" + combining acute) matches the
  # precomposed name it stands for. Both halves of the search use the cleaned query.
  defp clean_query(query) do
    query = String.replace(query, ~r/[\x00-\x1F\x7F]/, " ")

    case :unicode.characters_to_nfc_binary(query) do
      normalised when is_binary(normalised) -> normalised
      _invalid -> ""
    end
  end

  # Prefix-matching tsquery from the words of the query ("impl" -> "impl:*"), or nil
  # when no word is left. Only letters and digits of any script survive, so none of
  # the tsquery operators (& | ! : ( ) < > ') can reach to_tsquery; punctuation acts
  # as a word separator ("foo/bar" searches foo and bar). Combining marks are kept so
  # a letter with a mark that has no precomposed form stays one word.
  defp prepare_ts_query(query) do
    query
    |> String.replace(~r/[^\p{L}\p{N}\p{M}\s]/u, " ")
    |> String.split(~r/\s+/u, trim: true)
    |> case do
      [] -> nil
      words -> Enum.map_join(words, " & ", &"#{&1}:*")
    end
  end

  ## Indexing functions

  @doc """
  Indexes a customer for search.
  """
  def index_customer(%{id: id, organization_id: org_id, name: name} = customer) do
    Repo.ensure_org_context(fn ->
      content = build_customer_content(customer)

      upsert_index(%{
        organization_id: org_id,
        searchable_type: "customer",
        searchable_id: id,
        title: name,
        subtitle: customer.key,
        path_ids: %{customer_id: id},
        content: content
      })
    end)
  end

  defp build_customer_content(customer) do
    [
      customer.name,
      customer.key,
      customer.country,
      customer.description
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  @doc """
  Indexes a project for search. Includes customer name in content.
  """
  def index_project(%{id: id, customer: customer} = project) when not is_nil(customer) do
    Repo.ensure_org_context(fn ->
      content = build_project_content(project)

      upsert_index(%{
        organization_id: customer.organization_id,
        searchable_type: "project",
        searchable_id: id,
        project_id: id,
        title: project.name,
        subtitle: customer.name,
        path_ids: %{customer_id: customer.id, project_id: id},
        content: content
      })
    end)
  end

  def index_project(%{id: _id, customer_id: customer_id} = project) do
    Repo.ensure_org_context(fn ->
      case Repo.get(Estimate.CRM.Customer, customer_id) do
        nil -> {:error, :customer_not_found}
        customer -> index_project(%{project | customer: customer})
      end
    end)
  end

  defp build_project_content(project) do
    [
      project.name,
      project.key,
      project.short_description,
      project.detailed_description,
      project.customer.name,
      project.customer.key
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  @doc """
  Indexes an estimation for search. Includes project, customer, and ALL task names.
  """
  def index_estimation(%{id: id, project: project} = estimation) when not is_nil(project) do
    Repo.ensure_org_context(fn ->
      # A no-op when the customer is already loaded
      project = Repo.preload(project, :customer)

      # Load tasks via epics
      estimation = Repo.preload(estimation, [epics: :tasks], force: true)
      content = build_estimation_content(estimation, project)

      upsert_index(%{
        organization_id: project.customer.organization_id,
        searchable_type: "estimation",
        searchable_id: id,
        project_id: project.id,
        title: estimation.name,
        subtitle: "#{project.customer.name} / #{project.name}",
        path_ids: %{
          customer_id: project.customer.id,
          project_id: project.id,
          estimation_id: id
        },
        content: content
      })
    end)
  end

  def index_estimation(%{id: _id, project_id: project_id} = estimation) do
    Repo.ensure_org_context(fn ->
      case Repo.get(Estimate.Portfolio.Project, project_id) do
        nil -> {:error, :project_not_found}
        project -> index_estimation(%{estimation | project: Repo.preload(project, :customer)})
      end
    end)
  end

  defp build_estimation_content(estimation, project) do
    task_names =
      estimation.epics
      |> Enum.flat_map(& &1.tasks)
      |> Enum.map(& &1.name)

    epic_names = Enum.map(estimation.epics, & &1.name)

    [
      estimation.name,
      estimation.description,
      project.name,
      project.key,
      project.customer.name,
      project.customer.key
      | epic_names ++ task_names
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  @doc """
  Removes an entry from the search index.

  Not needed when a project is deleted (directly or through its customer): the
  `search_index.project_id` foreign key cascades the project's and its
  estimations' rows.
  """
  def remove_index(type, id) do
    Repo.ensure_org_context(fn ->
      from(s in SearchIndex,
        where: s.searchable_type == ^type and s.searchable_id == ^id
      )
      |> Repo.delete_all()

      :ok
    end)
  end

  # INSERT … ON CONFLICT DO UPDATE: under RLS the new row and the conflicting row
  # must pass the search_index policies (all the same predicate), so only a
  # caller who can see the entity (admin or project collaborator; anyone for a
  # customer) can write its row. A caller who cannot raises a Postgres
  # insufficient_privilege error.
  defp upsert_index(attrs) do
    attrs = Map.update!(attrs, :title, &fit_column/1)
    attrs = Map.update(attrs, :subtitle, nil, &fit_column/1)

    %SearchIndex{}
    |> SearchIndex.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:project_id, :title, :subtitle, :path_ids, :content, :updated_at]},
      conflict_target: [:searchable_type, :searchable_id]
    )
  end

  # title and subtitle are varchar(255); an estimation's subtitle joins two names of
  # up to 200 characters each, so cut (by grapheme) instead of failing the index write.
  defp fit_column(nil), do: nil

  defp fit_column(text) do
    text = normalise(text)

    if codepoint_length(text) <= @column_max,
      do: text,
      else: take_codepoints(String.graphemes(text), @column_max, [])
  end

  # Whole graphemes while the running code-point count stays within `left`, so the
  # cut never leaves a dangling combining mark.
  defp take_codepoints([], _left, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp take_codepoints([grapheme | rest], left, acc) do
    size = codepoint_length(grapheme)

    if size > left,
      do: acc |> Enum.reverse() |> IO.iodata_to_binary(),
      else: take_codepoints(rest, left - size, [grapheme | acc])
  end

  defp codepoint_length(text), do: text |> String.to_charlist() |> length()

  defp normalise(text) do
    case :unicode.characters_to_nfc_binary(text) do
      nfc when is_binary(nfc) -> nfc
      _ -> text
    end
  end

  ## Bulk reindex

  @doc """
  Reindexes all entities of every organization. Safe to call from a running release
  node (it has no Mix): `bin/estimate rpc "Estimate.Search.reindex_all()"`.
  """
  def reindex_all do
    org_ids =
      Repo.without_rls(fn ->
        Repo.all(from(o in Estimate.Accounts.Organization, select: o.id))
      end)

    Enum.each(org_ids, &reindex_all/1)
  end

  @doc """
  Reindexes all entities for an organization. An operator operation, not a request:
  it runs as the table owner (`Repo.without_rls/1`), since under the restricted
  role without an organization context row-level security would hide every source row.
  """
  def reindex_all(org_id) do
    Repo.without_rls(fn ->
      reindex_customers(org_id)
      reindex_projects(org_id)
      reindex_estimations(org_id)
      :ok
    end)
  end

  defp reindex_customers(org_id) do
    from(c in Estimate.CRM.Customer, where: c.organization_id == ^org_id)
    |> Repo.all()
    |> Enum.each(&index_customer/1)
  end

  defp reindex_projects(org_id) do
    from(p in Estimate.Portfolio.Project,
      join: c in assoc(p, :customer),
      where: c.organization_id == ^org_id,
      preload: [:customer]
    )
    |> Repo.all()
    |> Enum.each(&index_project/1)
  end

  defp reindex_estimations(org_id) do
    from(e in Estimate.EstimationEngine.Estimation,
      join: p in assoc(e, :project),
      join: c in assoc(p, :customer),
      where: c.organization_id == ^org_id and is_nil(e.deleted_at),
      preload: [project: [:customer]]
    )
    |> Repo.all()
    |> Enum.each(&index_estimation/1)
  end
end
