defmodule Estimate.AccountsSchemasTest do
  use Estimate.DataCase, async: true

  alias Estimate.Accounts.{Currency, JoinRequest, Membership}

  test "Membership.roles/0 and friends define the role vocabulary" do
    assert Membership.roles() == ~w(owner admin member)
    assert Membership.admin_roles() == ~w(owner admin)
    # owner is never assignable through an invite
    assert Membership.assignable_roles() == ~w(admin member)
  end

  test "Membership.changeset/2 rejects an unknown role" do
    cs =
      Membership.changeset(%Membership{}, %{
        role: "superuser",
        user_id: Ecto.UUID.generate(),
        organization_id: Ecto.UUID.generate()
      })

    assert %{role: ["is invalid"]} = errors_on(cs)
  end

  test "JoinRequest.statuses/0 lists the lifecycle states" do
    assert JoinRequest.statuses() == ~w(pending approved rejected)
  end

  describe "Currency.changeset/2 main-currency rate rule" do
    @attrs %{
      code: "xyz",
      name: "X",
      symbol: "x",
      organization_id: "00000000-0000-0000-0000-000000000001"
    }

    test "a main currency with a rate other than 1.0 is rejected" do
      cs =
        Currency.changeset(%Currency{}, Map.merge(@attrs, %{is_main: true, exchange_rate: "1.5"}))

      assert %{exchange_rate: ["must be 1.0 for main currency"]} = errors_on(cs)
    end

    test "a main currency with a rate below 1.0 is rejected too" do
      cs =
        Currency.changeset(%Currency{}, Map.merge(@attrs, %{is_main: true, exchange_rate: "0.5"}))

      assert %{exchange_rate: ["must be 1.0 for main currency"]} = errors_on(cs)
    end

    test "a main currency with rate 1 (any scale) is accepted" do
      cs =
        Currency.changeset(
          %Currency{},
          Map.merge(@attrs, %{is_main: true, exchange_rate: "1.00"})
        )

      assert cs.valid?
    end

    test "a non-main currency may have any positive rate" do
      cs = Currency.changeset(%Currency{}, Map.merge(@attrs, %{exchange_rate: "3.5"}))
      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :code) == "XYZ"
    end

    test "a main currency whose rate is nil is not flagged by the rate rule (validate_number owns that)" do
      cs =
        Currency.changeset(
          %Currency{exchange_rate: nil},
          Map.merge(@attrs, %{is_main: true})
        )

      refute Map.has_key?(errors_on(cs), :exchange_rate)
    end
  end
end
