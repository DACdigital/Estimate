defmodule EstimateWeb.OrgAuthProdActivityTest do
  # async: false — flips the global :env application setting so the hook takes
  # its production branch (supervised background task); the sandbox is shared
  # for the same reason, so that detached task can use the test's connection.
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.User
  alias Estimate.Repo

  setup do
    previous = Application.get_env(:estimate, :env)
    Application.put_env(:estimate, :env, :prod)
    on_exit(fn -> Application.put_env(:estimate, :env, previous) end)
    :ok
  end

  test "outside :test the activity touch runs as a supervised background task", %{conn: conn} do
    %{user: user, organization: org} = user_with_organization_fixture()

    {:ok, _lv, _html} = live(log_in_user(conn, user), ~p"/org/#{org.id}")

    # Wait for the child (if it is still running) instead of sleeping.
    for pid <- Task.Supervisor.children(Estimate.TaskSupervisor) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}
    end

    reloaded = Repo.get!(User, user.id)
    assert reloaded.last_org_id == org.id
    assert reloaded.last_active_at != nil
  end
end
