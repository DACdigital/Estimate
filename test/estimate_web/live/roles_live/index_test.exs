defmodule EstimateWeb.RolesLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Organizations.Currencies

  # Every organization is seeded with 8 role templates and a rate in USD (main
  # currency). EUR exists as a currency but has no rate yet.
  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    _ = membership_fixture(member, org, "member")

    %{
      org: org,
      owner: owner,
      member: member,
      usd: Currencies.get_currency_by_code(org.id, "USD"),
      eur: Currencies.get_currency_by_code(org.id, "EUR")
    }
  end

  defp assigns(lv), do: :sys.get_state(lv.pid).socket.assigns

  defp roles_path(org), do: ~p"/org/#{org.id}/roles"

  defp mount_as(conn, user, org) do
    {:ok, lv, _html} = live(log_in_user(conn, user), roles_path(org))
    lv
  end

  defp first_template(org), do: org.id |> Accounts.list_role_templates() |> hd()
  defp templates(org), do: Accounts.list_role_templates(org.id)

  defp rate_params(template, currency, rate_id, value) do
    %{
      "template-id" => template.id,
      "currency-id" => currency.id,
      "rate-id" => rate_id,
      "value" => value
    }
  end

  defp overhead_params(template, field, value),
    do: %{"template-id" => template.id, "field" => field, "value" => value}

  describe "page" do
    setup :setup_org

    test "admin sees a row per role, a cell per currency and the add form", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      assert has_element?(lv, "#roles-sortable[phx-hook=TemplateSortable]")
      assert has_element?(lv, "#roles-sortable [data-id='#{template.id}']")
      assert has_element?(lv, "#rate-#{template.id}-#{ctx.usd.id}")
      assert has_element?(lv, "#rate-#{template.id}-#{ctx.eur.id}")
      assert has_element?(lv, "#overhead-#{template.id}-pm_overhead")
      assert has_element?(lv, "#add-role-form")
      assert has_element?(lv, "#edit-role-#{template.id}")
    end

    test "member sees the rows read-only: disabled inputs, no forms, no sort hook", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      template = first_template(ctx.org)

      assert has_element?(lv, "#rate-#{template.id}-#{ctx.usd.id}[disabled]")
      assert has_element?(lv, "#overhead-#{template.id}-qa_overhead[disabled]")
      refute has_element?(lv, "#add-role-form")
      refute has_element?(lv, "#edit-role-#{template.id}")
      refute has_element?(lv, "#delete-role-#{template.id}")
      refute has_element?(lv, "#roles-sortable[phx-hook]")
    end

    test "shows the stored rate and overheads as values", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      ba = Enum.find(templates(ctx.org), &(&1.abbreviation == "BA"))

      assert has_element?(lv, "#rate-#{ba.id}-#{ctx.usd.id}[value='100.0']") or
               has_element?(lv, "#rate-#{ba.id}-#{ctx.usd.id}[value='100']")

      assert has_element?(lv, "#overhead-#{ba.id}-pm_overhead[value='15']")
      assert has_element?(lv, "#overhead-#{ba.id}-risk_buffer[value='10']")
    end

    test "a role template of another organization is not listed", ctx do
      %{organization: other} = user_with_organization_fixture()

      {:ok, foreign} =
        Accounts.create_role_template(other.id, %{"name" => "Foreign", "abbreviation" => "ZZ"})

      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      refute has_element?(lv, "[data-id='#{foreign.id}']")
    end
  end

  describe "add role" do
    setup :setup_org

    test "creates the role at the end with an upcased abbreviation", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)

      html =
        lv
        |> form("#add-role-form", %{"name" => "Data Engineer", "abbreviation" => "de"})
        |> render_submit()

      assert html =~ "Role added"
      created = List.last(templates(ctx.org))
      assert {created.name, created.abbreviation} == {"Data Engineer", "DE"}
      assert has_element?(lv, "[data-id='#{created.id}']")
    end

    test "a blank name is refused with a flash and nothing is created", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      before_count = length(templates(ctx.org))

      html =
        lv |> form("#add-role-form", %{"name" => "", "abbreviation" => "XX"}) |> render_submit()

      assert html =~ "Could not add role. Check name and abbreviation."
      assert length(templates(ctx.org)) == before_count
    end

    test "a duplicate abbreviation is refused", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      before_count = length(templates(ctx.org))

      html =
        lv
        |> form("#add-role-form", %{"name" => "Other BA", "abbreviation" => "ba"})
        |> render_submit()

      assert html =~ "Could not add role. Check name and abbreviation."
      assert length(templates(ctx.org)) == before_count
    end
  end

  describe "rename role" do
    setup :setup_org

    test "edit swaps the row for an inline form; cancel restores it", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#edit-role-#{template.id}") |> render_click()
      assert has_element?(lv, "#edit-role-form input[name=name][value='#{template.name}']")
      refute has_element?(lv, "#edit-role-#{template.id}")

      render_click(lv, "cancel_edit", %{})
      refute has_element?(lv, "#edit-role-form")
      assert has_element?(lv, "#edit-role-#{template.id}")
    end

    test "saving persists name and abbreviation and closes the form", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)
      lv |> element("#edit-role-#{template.id}") |> render_click()

      html =
        lv
        |> form("#edit-role-form", %{"name" => "Lead Analyst", "abbreviation" => "la"})
        |> render_submit()

      assert html =~ "Role updated"
      reloaded = Accounts.get_role_template!(template.id, ctx.org.id)
      assert {reloaded.name, reloaded.abbreviation} == {"Lead Analyst", "LA"}
      refute has_element?(lv, "#edit-role-form")
    end

    test "a blank name is refused: flash, form stays open, row unchanged", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)
      lv |> element("#edit-role-#{template.id}") |> render_click()

      html =
        lv |> form("#edit-role-form", %{"name" => "", "abbreviation" => "BA"}) |> render_submit()

      assert html =~ "Could not update role."
      assert has_element?(lv, "#edit-role-form")
      assert Accounts.get_role_template!(template.id, ctx.org.id).name == template.name
    end
  end

  describe "delete role" do
    setup :setup_org

    test "requires confirmation; cancel keeps the role", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#delete-role-#{template.id}") |> render_click()
      assert has_element?(lv, "#delete-template-modal", template.name)

      lv |> element("#delete-template-modal button[phx-click=cancel_delete]") |> render_click()
      refute has_element?(lv, "#delete-template-modal")
      assert Accounts.get_role_template!(template.id, ctx.org.id)
    end

    test "confirming deletes the role and its row", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#delete-role-#{template.id}") |> render_click()

      html =
        lv
        |> element("#delete-template-modal button[phx-click=delete_template]")
        |> render_click()

      assert html =~ "Role deleted"
      refute has_element?(lv, "[data-id='#{template.id}']")
      refute template.id in Enum.map(templates(ctx.org), & &1.id)
    end
  end

  describe "rates" do
    setup :setup_org

    test "typing a rate into an empty currency cell creates it", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#rate-#{template.id}-#{ctx.eur.id}") |> render_blur(%{"value" => "42.5"})

      rate = Accounts.get_role_template_rate(template.id, ctx.eur.id)
      assert Decimal.equal?(rate.hourly_rate, "42.5")
      assert has_element?(lv, "#rate-#{template.id}-#{ctx.eur.id}[value='42.5']")
    end

    test "changing an existing rate updates it in place", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)
      [usd_rate] = template.rates

      lv |> element("#rate-#{template.id}-#{ctx.usd.id}") |> render_blur(%{"value" => "77"})

      reloaded = Accounts.get_role_template_rate(template.id, ctx.usd.id)
      assert reloaded.id == usd_rate.id
      assert Decimal.equal?(reloaded.hourly_rate, 77)
    end

    test "clearing an existing rate deletes it", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#rate-#{template.id}-#{ctx.usd.id}") |> render_blur(%{"value" => ""})

      assert Accounts.get_role_template_rate(template.id, ctx.usd.id) == nil
    end

    test "a negative rate flashes 'Rate must be positive' and keeps the stored rate", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)
      [usd_rate] = template.rates

      html =
        lv |> element("#rate-#{template.id}-#{ctx.usd.id}") |> render_blur(%{"value" => "-5"})

      assert html =~ "Rate must be positive"

      assert Decimal.equal?(
               Accounts.get_role_template_rate(template.id, ctx.usd.id).hourly_rate,
               usd_rate.hourly_rate
             )
    end

    test "a non-number flashes 'Invalid rate'; an empty value on an empty cell does too", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      html =
        lv |> element("#rate-#{template.id}-#{ctx.eur.id}") |> render_blur(%{"value" => "abc"})

      assert html =~ "Invalid rate"

      html = lv |> element("#rate-#{template.id}-#{ctx.eur.id}") |> render_blur(%{"value" => ""})
      assert html =~ "Invalid rate"
      assert Accounts.get_role_template_rate(template.id, ctx.eur.id) == nil
    end

    test "a rate beyond the column limit flashes 'Could not update rate'", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      html =
        lv
        |> element("#rate-#{template.id}-#{ctx.eur.id}")
        |> render_blur(%{"value" => "1000000000"})

      assert html =~ "Could not update rate"
      assert Accounts.get_role_template_rate(template.id, ctx.eur.id) == nil
    end
  end

  describe "overheads" do
    setup :setup_org

    test "each of the three overhead columns persists its own field", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      for {field, value} <- [{"pm_overhead", "21"}, {"qa_overhead", "22"}, {"risk_buffer", "23"}] do
        lv |> element("#overhead-#{template.id}-#{field}") |> render_blur(%{"value" => value})
      end

      reloaded = Accounts.get_role_template!(template.id, ctx.org.id)
      assert Decimal.equal?(reloaded.pm_overhead, 21)
      assert Decimal.equal?(reloaded.qa_overhead, 22)
      assert Decimal.equal?(reloaded.risk_buffer, 23)
      assert has_element?(lv, "#overhead-#{template.id}-qa_overhead[value='22']")
    end

    test "the bounds 0 and 100 are accepted", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      lv |> element("#overhead-#{template.id}-pm_overhead") |> render_blur(%{"value" => "100"})
      lv |> element("#overhead-#{template.id}-qa_overhead") |> render_blur(%{"value" => "0"})

      reloaded = Accounts.get_role_template!(template.id, ctx.org.id)
      assert Decimal.equal?(reloaded.pm_overhead, 100)
      assert Decimal.equal?(reloaded.qa_overhead, 0)
    end

    test "values outside 0..100 are refused with a flash", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      for bad <- ["101", "-1"] do
        html =
          lv |> element("#overhead-#{template.id}-pm_overhead") |> render_blur(%{"value" => bad})

        assert html =~ "Value must be between 0 and 100"
      end

      assert Decimal.equal?(
               Accounts.get_role_template!(template.id, ctx.org.id).pm_overhead,
               template.pm_overhead
             )
    end

    test "a non-number is refused with 'Invalid number'", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      html =
        lv |> element("#overhead-#{template.id}-qa_overhead") |> render_blur(%{"value" => "lots"})

      assert html =~ "Invalid number"

      assert Decimal.equal?(
               Accounts.get_role_template!(template.id, ctx.org.id).qa_overhead,
               template.qa_overhead
             )
    end

    test "a field outside the three overhead columns is ignored", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      html = render_hook(lv, "update_overhead", overhead_params(template, "name", "5"))

      refute html =~ "Not authorized"
      assert Accounts.get_role_template!(template.id, ctx.org.id).name == template.name
    end
  end

  describe "member (non-admin) forged events" do
    setup :setup_org

    # Each row: event, payload builder. The handler is `require_admin/2`; a member's
    # event must flash "Not authorized" and leave the data untouched.
    test "add_template", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      before_count = length(templates(ctx.org))

      html = render_hook(lv, "add_template", %{"name" => "Sneaky", "abbreviation" => "SN"})

      assert html =~ "Not authorized"
      assert length(templates(ctx.org)) == before_count
    end

    test "update_template", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      template = first_template(ctx.org)

      html =
        render_hook(lv, "update_template", %{
          "template_id" => template.id,
          "name" => "Hijacked",
          "abbreviation" => "HJ"
        })

      assert html =~ "Not authorized"
      assert Accounts.get_role_template!(template.id, ctx.org.id).name == template.name
    end

    test "update_rate", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      template = first_template(ctx.org)
      [usd_rate] = template.rates

      html = render_hook(lv, "update_rate", rate_params(template, ctx.usd, usd_rate.id, "1"))

      assert html =~ "Not authorized"

      assert Decimal.equal?(
               Accounts.get_role_template_rate(template.id, ctx.usd.id).hourly_rate,
               usd_rate.hourly_rate
             )
    end

    test "update_overhead", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      template = first_template(ctx.org)

      html = render_hook(lv, "update_overhead", overhead_params(template, "pm_overhead", "99"))

      assert html =~ "Not authorized"

      assert Decimal.equal?(
               Accounts.get_role_template!(template.id, ctx.org.id).pm_overhead,
               template.pm_overhead
             )
    end

    test "confirm_delete does not open the modal, and delete_template removes nothing", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      template = first_template(ctx.org)

      assert render_hook(lv, "confirm_delete", %{"id" => template.id}) =~ "Not authorized"
      refute has_element?(lv, "#delete-template-modal")

      assert render_hook(lv, "delete_template", %{}) =~ "Not authorized"
      assert Accounts.get_role_template!(template.id, ctx.org.id)
    end

    test "reorder_roles", ctx do
      lv = mount_as(ctx.conn, ctx.member, ctx.org)
      ids = Enum.map(templates(ctx.org), & &1.id)

      html = render_hook(lv, "reorder_roles", %{"ids" => Enum.reverse(ids)})

      assert html =~ "Not authorized"
      assert Enum.map(templates(ctx.org), & &1.id) == ids
    end
  end

  describe "forged ids: unknown, another organization's and malformed all answer alike" do
    setup :setup_org

    defp snapshot(org) do
      for t <- Accounts.list_role_templates(org.id) do
        {t.id, t.name, t.abbreviation, t.pm_overhead, Enum.map(t.rates, &{&1.id, &1.hourly_rate})}
      end
    end

    defp forged_ids do
      %{organization: other} = user_with_organization_fixture()
      foreign = first_template(other)
      [foreign_rate] = foreign.rates
      {other, foreign, foreign_rate, [Ecto.UUID.generate(), "not-a-uuid"]}
    end

    test "update_template, confirm_delete and update_overhead: 'Role not found', nothing changed",
         ctx do
      {other, foreign, _rate, ids} = forged_ids()
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      before_own = snapshot(ctx.org)
      before_other = snapshot(other)

      for id <- [foreign.id | ids] do
        events = [
          {"update_template", %{"template_id" => id, "name" => "Hacked", "abbreviation" => "HK"}},
          {"confirm_delete", %{"id" => id}},
          {"update_overhead", %{"template-id" => id, "field" => "pm_overhead", "value" => "9"}}
        ]

        for {event, payload} <- events do
          render_click(lv, "lv:clear-flash", %{"key" => "error"})

          assert render_hook(lv, event, payload) =~ "Role not found", "#{event} #{id}"
          assert has_element?(lv, "#flash-error", "Role not found")
          assert assigns(lv).deleting_template == nil
        end
      end

      assert snapshot(ctx.org) == before_own
      assert snapshot(other) == before_other
    end

    test "update_rate: forged rate id, template id or currency id, nothing changed", ctx do
      {other, foreign, foreign_rate, ids} = forged_ids()
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      own = first_template(ctx.org)
      before_own = snapshot(ctx.org)
      before_other = snapshot(other)

      foreign_currency_id =
        Estimate.Repo.without_rls(fn ->
          Estimate.Repo.one!(
            from(c in Estimate.Accounts.Currency,
              where: c.organization_id == ^other.id,
              limit: 1,
              select: c.id
            )
          )
        end)

      for id <- [foreign_rate.id | ids], value <- ["5", ""] do
        render_click(lv, "lv:clear-flash", %{"key" => "error"})

        payload = %{
          "template-id" => own.id,
          "currency-id" => ctx.usd.id,
          "rate-id" => id,
          "value" => value
        }

        assert render_hook(lv, "update_rate", payload) =~ "Role not found", "rate #{id} #{value}"
      end

      # creating a rate (empty rate id) for a forged template
      for id <- [foreign.id | ids] do
        render_click(lv, "lv:clear-flash", %{"key" => "error"})

        payload = %{
          "template-id" => id,
          "currency-id" => ctx.eur.id,
          "rate-id" => "",
          "value" => "5"
        }

        assert render_hook(lv, "update_rate", payload) =~ "Role not found", "template #{id}"
      end

      # creating a rate for a forged currency
      for id <- [foreign_currency_id | ids] do
        render_click(lv, "lv:clear-flash", %{"key" => "error"})

        payload = %{
          "template-id" => own.id,
          "currency-id" => id,
          "rate-id" => "",
          "value" => "5"
        }

        assert render_hook(lv, "update_rate", payload) =~ "Currency not found",
               "currency #{id}"
      end

      assert snapshot(ctx.org) == before_own
      assert snapshot(other) == before_other
    end

    test "the view still answers a valid event afterwards", ctx do
      lv = mount_as(ctx.conn, ctx.owner, ctx.org)
      template = first_template(ctx.org)

      render_hook(lv, "confirm_delete", %{"id" => "not-a-uuid"})
      render_hook(lv, "confirm_delete", %{"id" => template.id})

      assert assigns(lv).deleting_template.id == template.id
    end
  end
end
