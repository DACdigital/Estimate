defmodule EstimateWeb.JoinRequestLive.NewTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Organizations
  alias Estimate.Repo

  @password "a_valid_password!"

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org}
  end

  defp pending(org_id), do: Organizations.list_pending_join_requests(org_id)

  defp join_form(lv, attrs),
    do: form(lv, ~s(form[phx-submit="register_and_request_join"]), user: attrs)

  describe "signed-in user" do
    test "requesting access creates exactly one pending request and swaps the button for a notice",
         %{conn: conn, org: org} do
      user = user_fixture()
      {:ok, lv, html} = live(log_in_user(conn, user), ~p"/organizations/#{org.id}/join")
      assert html =~ "Join #{org.name}"
      assert pending(org.id) == []

      html = lv |> element("button", "Request to Join") |> render_click()

      assert html =~ "Join request submitted!"
      assert html =~ "pending approval"
      refute has_element?(lv, ~s(button[phx-click="request_join"]))
      assert [%{user_id: user_id, status: "pending"}] = pending(org.id)
      assert user_id == user.id
    end

    test "a request already pending shows the notice instead of the button, no second row",
         %{conn: conn, org: org} do
      user = user_fixture()
      {:ok, _} = Organizations.create_join_request(user.id, org.id)

      {:ok, lv, html} = live(log_in_user(conn, user), ~p"/organizations/#{org.id}/join")

      assert html =~ "pending approval"
      refute has_element?(lv, ~s(button[phx-click="request_join"]))
      assert length(pending(org.id)) == 1
    end

    test "a duplicate submitted from a stale page is refused with a flash and no second row",
         %{conn: conn, org: org} do
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations/#{org.id}/join")
      # the same user requested in another tab after this page loaded
      {:ok, _} = Organizations.create_join_request(user.id, org.id)

      html = lv |> element("button", "Request to Join") |> render_click()

      assert html =~ "Could not submit join request"
      assert length(pending(org.id)) == 1
    end

    # Production shape: the connection runs as estimate_app (RLS in force) and
    # the requester has no organization context (not a member yet).
    test "under RLS a pending request shows the notice; only the user's own request is read",
         %{conn: conn, org: org} do
      user = user_fixture()
      {:ok, _} = Organizations.create_join_request(user.id, org.id)
      # someone else's pending request in the same organization
      {:ok, _} = Organizations.create_join_request(user_fixture().id, org.id)
      conn = log_in_user(conn, user)
      Repo.assume_app_role()

      {statements, {lv, html}} =
        capture_sql(fn ->
          {:ok, lv, html} = live(conn, ~p"/organizations/#{org.id}/join")
          {lv, html}
        end)

      assert html =~ "pending approval"
      refute has_element?(lv, ~s(button[phx-click="request_join"]))

      join_request_reads =
        for {pid, sql, params} <- statements,
            pid in [self(), lv.pid],
            sql =~ ~s("join_requests"),
            do: {sql, params}

      assert join_request_reads != []

      for {sql, params} <- join_request_reads do
        assert user.id in params and org.id in params,
               "join_requests read without the user's and org's ids: #{sql}"
      end
    end

    test "under RLS requesting access creates the request and shows the notice",
         %{conn: conn, org: org} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      Repo.assume_app_role()

      {:ok, lv, _} = live(conn, ~p"/organizations/#{org.id}/join")
      html = lv |> element("button", "Request to Join") |> render_click()

      assert html =~ "Join request submitted!"
      assert %{status: "pending"} = Organizations.get_pending_join_request(user.id, org.id)
    end

    test "an existing member is told so, gets a link into the org and no request button",
         %{conn: conn, org: org} do
      member = user_fixture()
      membership_fixture(member, org)

      {:ok, lv, html} = live(log_in_user(conn, member), ~p"/organizations/#{org.id}/join")

      assert html =~ "already a member"
      assert has_element?(lv, ~s(a[href="/org/#{org.id}"]))
      refute has_element?(lv, ~s(button[phx-click="request_join"]))
      assert pending(org.id) == []
    end

    test "an unknown organization shows the not-found state and offers no action",
         %{conn: conn} do
      user = user_fixture()

      {:ok, lv, html} =
        live(log_in_user(conn, user), ~p"/organizations/#{Ecto.UUID.generate()}/join")

      assert html =~ "Organization Not Found"
      refute has_element?(lv, ~s(button[phx-click="request_join"]))
    end

    test "a malformed organization id shows the not-found state, not an error page",
         %{conn: conn} do
      {:ok, lv, html} =
        live(log_in_user(conn, user_fixture()), ~p"/organizations/not-a-uuid/join")

      assert html =~ "Organization Not Found"
      refute has_element?(lv, ~s(button[phx-click="request_join"]))
    end
  end

  describe "logged-out visitor" do
    test "sees the registration form and sign-in link carrying return_to", %{conn: conn, org: org} do
      {:ok, lv, html} = live(conn, ~p"/organizations/#{org.id}/join")

      assert html =~ "Join #{org.name}"
      assert has_element?(lv, ~s(form[phx-submit="register_and_request_join"]))
      return_to = URI.encode_www_form("/organizations/#{org.id}/join")
      assert has_element?(lv, ~s(a[href="/users/log_in?return_to=#{return_to}"]))
    end

    test "registering creates the user with a pending request and NO membership",
         %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/organizations/#{org.id}/join")

      lv
      |> join_form(%{name: "Joiner", email: "joiner@example.com", password: @password})
      |> render_submit()

      flash = assert_redirect(lv, ~p"/users/log_in")
      assert flash["info"] =~ "pending approval"
      user = Accounts.get_user_by_email("joiner@example.com")
      assert [%{user_id: user_id}] = pending(org.id)
      assert user_id == user.id
      refute Organizations.get_user_membership(user.id, org.id)
    end

    test "under RLS registering creates the user with a pending request",
         %{conn: conn, org: org} do
      Repo.assume_app_role()
      {:ok, lv, _} = live(conn, ~p"/organizations/#{org.id}/join")

      lv
      |> join_form(%{name: "Joiner", email: "joiner-rls@example.com", password: @password})
      |> render_submit()

      assert_redirect(lv, ~p"/users/log_in")
      user = Accounts.get_user_by_email("joiner-rls@example.com")
      assert %{status: "pending"} = Organizations.get_pending_join_request(user.id, org.id)
    end

    test "invalid fields are shown on change and on submit; nothing is created",
         %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/organizations/#{org.id}/join")

      html =
        lv
        |> join_form(%{name: "J", email: "bad", password: "short"})
        |> render_change()

      assert html =~ "must have the @ sign and no spaces"

      html =
        lv
        |> join_form(%{name: "J", email: "bad", password: "short"})
        |> render_submit()

      assert html =~ "should be at least"
      refute Accounts.get_user_by_email("bad")
      assert pending(org.id) == []
    end

    test "an e-mail that is already registered is refused and creates no request",
         %{conn: conn, org: org} do
      existing = user_fixture()
      {:ok, lv, _} = live(conn, ~p"/organizations/#{org.id}/join")

      html =
        lv
        |> join_form(%{name: "Dup", email: existing.email, password: @password})
        |> render_submit()

      assert html =~ "has already been taken"
      assert pending(org.id) == []
    end

    test "an unknown organization shows the not-found state", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/organizations/#{Ecto.UUID.generate()}/join")

      assert html =~ "Organization Not Found"
      refute has_element?(lv, "#registration_form")
    end

    test "a malformed organization id shows the not-found state", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/organizations/not-a-uuid/join")

      assert html =~ "Organization Not Found"
      refute has_element?(lv, "#registration_form")
    end
  end

  # async test: the handler is global, so each statement carries the pid that
  # ran it and the test keeps only its own processes' statements.
  defp capture_sql(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      fn _event, _measurements, meta, _config ->
        send(test_pid, {:sql, self(), meta.query, Map.get(meta, :cast_params, meta.params)})
      end,
      nil
    )

    result =
      try do
        fun.()
      after
        :telemetry.detach(handler_id)
      end

    {drain_sql([]), result}
  end

  defp drain_sql(acc) do
    receive do
      {:sql, pid, sql, params} -> drain_sql([{pid, sql, params} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
