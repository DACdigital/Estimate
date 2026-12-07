defmodule Estimate.RepoRLSContextTest do
  # async: false — flips Application env (:env), System env and argv, and
  # changes the role of the sandbox connection; all of it is global or
  # connection-wide.
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.Currency
  alias Estimate.Organizations.Currencies

  defp current_user_role do
    %{rows: [[role]]} = Repo.query!("SELECT current_user", [])
    role
  end

  defp setting(name) do
    %{rows: [[v]]} = Repo.query!("SELECT current_setting($1, true)", [name])
    v
  end

  setup do
    login_role = current_user_role()
    refute login_role == "estimate_app"

    on_exit(fn ->
      Process.delete(:rls_org_id)
      Process.delete(:rls_user_id)
      Process.delete(:rls_ctx)
    end)

    %{login_role: login_role}
  end

  describe "put_org_id/1 and put_user_id/1" do
    test "pin the ids that ensure_org_context/1 and with_org_context/2 use" do
      org_id = Ecto.UUID.generate()
      user_id = Ecto.UUID.generate()

      Repo.put_org_id(org_id)
      Repo.put_user_id(user_id)

      assert Repo.ensure_org_context(fn ->
               {current_user_role(), setting("app.current_org_id"),
                setting("app.current_user_id"), Process.get(:rls_ctx)}
             end) == {"estimate_app", org_id, user_id, {org_id, user_id}}
    end
  end

  describe "ensure_org_context/1" do
    test "without a pinned org it runs fun as-is: no role change, no marker", %{
      login_role: login_role
    } do
      assert Repo.ensure_org_context(fn ->
               {current_user_role(), Process.get(:rls_ctx)}
             end) == {login_role, nil}
    end

    test "with a pinned org the context holds inside fun and is gone afterwards", %{
      login_role: login_role
    } do
      org_id = Ecto.UUID.generate()
      Repo.put_org_id(org_id)

      assert Repo.ensure_org_context(fn ->
               {current_user_role(), setting("app.current_org_id")}
             end) ==
               {"estimate_app", org_id}

      assert current_user_role() == login_role
      assert setting("app.current_org_id") == ""
      assert Process.get(:rls_ctx) == nil
    end
  end

  describe "with_org_context/2" do
    test "the marker holds the active {org, user} and nesting restores the outer marker", %{
      login_role: login_role
    } do
      org_a = Ecto.UUID.generate()
      org_b = Ecto.UUID.generate()
      user = Ecto.UUID.generate()
      Repo.put_user_id(user)

      Repo.with_org_context(org_a, fn ->
        assert Process.get(:rls_ctx) == {org_a, user}

        Repo.with_org_context(org_b, fn ->
          assert Process.get(:rls_ctx) == {org_b, user}
          assert setting("app.current_org_id") == org_b
        end)

        assert Process.get(:rls_ctx) == {org_a, user}
        assert setting("app.current_org_id") == org_a
        assert current_user_role() == "estimate_app"
      end)

      assert Process.get(:rls_ctx) == nil
      assert current_user_role() == login_role
    end

    test "without a pinned user the connection's existing user context is kept, then restored" do
      org_id = Ecto.UUID.generate()
      existing_user = Ecto.UUID.generate()
      Repo.set_user_context(existing_user)

      assert Repo.with_org_context(org_id, fn -> setting("app.current_user_id") end) ==
               existing_user

      assert setting("app.current_user_id") == existing_user
    end

    test "returns the value of fun" do
      assert Repo.with_org_context(Ecto.UUID.generate(), fn -> :result end) == :result
    end

    test "a failing restore clears the marker, logs, and re-raises" do
      org_id = Ecto.UUID.generate()

      log =
        capture_log(fn ->
          # Moving the session to estimate_app makes the restore's
          # set_config('role', <login role>) fail with insufficient privilege.
          assert_raise Postgrex.Error, ~r/permission denied/, fn ->
            Repo.with_org_context(org_id, fn ->
              Repo.query!("SET SESSION AUTHORIZATION estimate_app", [])
            end)
          end
        end)

      assert Process.get(:rls_ctx) == nil
      assert log =~ "with_org_context: restore failed, marker cleared"

      Repo.query!("RESET SESSION AUTHORIZATION", [])
    end
  end

  describe "without_rls/1 marker" do
    test "the :rls_ctx marker is hidden inside fun and put back afterwards" do
      org_id = Ecto.UUID.generate()
      user_id = Ecto.UUID.generate()
      Repo.put_user_id(user_id)

      Repo.with_org_context(org_id, fn ->
        assert Repo.without_rls(fn -> Process.get(:rls_ctx) end) == nil
        assert Process.get(:rls_ctx) == {org_id, user_id}
      end)
    end

    test "restores the login role when it runs under a plain connection", %{
      login_role: login_role
    } do
      assert Repo.without_rls(fn -> current_user_role() end) == login_role
      assert current_user_role() == login_role
    end
  end

  describe "assume_app_role/0, set_org_context/1, set_user_context/1, clear_org_context/0" do
    test "assume_app_role switches the connection to estimate_app" do
      Repo.assume_app_role()
      assert current_user_role() == "estimate_app"
    end

    test "set and clear the org/user settings" do
      org_id = Ecto.UUID.generate()
      user_id = Ecto.UUID.generate()

      Repo.set_org_context(org_id)
      Repo.set_user_context(user_id)
      assert setting("app.current_org_id") == org_id
      assert setting("app.current_user_id") == user_id

      Repo.clear_org_context()
      assert setting("app.current_org_id") == ""
      assert setting("app.current_user_id") == user_id
    end
  end

  describe "prepare_query/3 :org_id option" do
    test "restricts every query that passes the option to that organization" do
      %{organization: org_a} = user_with_organization_fixture()
      %{organization: org_b} = user_with_organization_fixture()

      assert Repo.all(Currency) |> Enum.map(& &1.organization_id) |> Enum.uniq() |> length() >= 2

      scoped = Repo.all(Currency, org_id: org_a.id)
      assert scoped != []
      assert Enum.all?(scoped, &(&1.organization_id == org_a.id))

      assert Enum.map(scoped, & &1.id) |> Enum.sort() ==
               Currencies.list_currencies(org_a.id) |> Enum.map(& &1.id) |> Enum.sort()

      refute Enum.any?(Repo.all(Currency, org_id: org_b.id), &(&1.organization_id == org_a.id))
    end

    test "without the option the query is untouched" do
      %{organization: org} = user_with_organization_fixture()
      %{organization: _other} = user_with_organization_fixture()
      assert length(Repo.all(Currency)) > length(Currencies.list_currencies(org.id))
    end
  end

  describe "after_connect/1" do
    test "a fresh connection drops to estimate_app with empty org and user context" do
      config = Repo.config()

      conn =
        start_supervised!(
          {Postgrex, Keyword.take(config, [:hostname, :port, :database, :username, :password])}
        )

      # Pre-pollute the fresh session so the "clears stale context" claim is real.
      Postgrex.query!(conn, "SELECT set_config('app.current_org_id', 'stale-org', false)", [])
      Postgrex.query!(conn, "SELECT set_config('app.current_user_id', 'stale-user', false)", [])

      Repo.after_connect(conn)

      assert %{rows: [["estimate_app", "", ""]]} =
               Postgrex.query!(
                 conn,
                 "SELECT current_user::text, current_setting('app.current_org_id', true), current_setting('app.current_user_id', true)",
                 []
               )
    end
  end

  describe "init/2 (after_connect skipping)" do
    @config [hostname: "h", after_connect: {Estimate.Repo, :after_connect, []}]

    setup do
      prev_env = Application.get_env(:estimate, :env)
      prev_skip = System.get_env("SKIP_RLS_ROLE")
      prev_argv = System.argv()

      on_exit(fn ->
        Application.put_env(:estimate, :env, prev_env)

        if prev_skip,
          do: System.put_env("SKIP_RLS_ROLE", prev_skip),
          else: System.delete_env("SKIP_RLS_ROLE")

        System.argv(prev_argv)
      end)

      System.delete_env("SKIP_RLS_ROLE")
      System.argv([])
      :ok
    end

    test "in the test environment after_connect is dropped" do
      assert {:ok, config} = Repo.init(:supervisor, @config)
      refute Keyword.has_key?(config, :after_connect)
      assert config[:hostname] == "h"
    end

    test "outside test, a normal boot keeps after_connect (the SET ROLE estimate_app hook)" do
      Application.put_env(:estimate, :env, :prod)
      assert {:ok, @config} = Repo.init(:supervisor, @config)
    end

    test "SKIP_RLS_ROLE=true drops it" do
      Application.put_env(:estimate, :env, :prod)
      System.put_env("SKIP_RLS_ROLE", "true")
      assert {:ok, config} = Repo.init(:supervisor, @config)
      refute Keyword.has_key?(config, :after_connect)
    end

    test "any other SKIP_RLS_ROLE value keeps it" do
      Application.put_env(:estimate, :env, :prod)
      System.put_env("SKIP_RLS_ROLE", "false")
      assert {:ok, @config} = Repo.init(:supervisor, @config)
    end

    for task <- ~w(setup ecto.migrate ecto.rollback ecto.reset ecto.setup ecto.create ecto.drop) do
      test "running `mix #{task}` drops it (DDL must run as the owner)" do
        Application.put_env(:estimate, :env, :prod)
        System.argv([unquote(task)])
        assert {:ok, config} = Repo.init(:supervisor, @config)
        refute Keyword.has_key?(config, :after_connect)
      end
    end

    test "an unrelated mix task keeps it" do
      Application.put_env(:estimate, :env, :prod)
      System.argv(["phx.server"])
      assert {:ok, @config} = Repo.init(:supervisor, @config)
    end
  end
end
