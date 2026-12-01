defmodule Estimate.AccountsTest do
  use Estimate.DataCase

  alias Estimate.Accounts
  alias Estimate.Accounts.RoleTemplate
  alias Estimate.MCP
  alias Estimate.MCP.OAuth
  alias Estimate.Organizations
  alias Estimate.Portfolio
  alias Estimate.Portfolio.ProjectCollaborator
  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.PortfolioFixtures

  describe "register_user_with_organization/2" do
    test "creates user, organization, and owner membership" do
      user_attrs = valid_user_attributes()
      org_attrs = %{name: "Test Org"}

      assert {:ok, %{user: user, organization: org, membership: membership}} =
               Accounts.register_user_with_organization(user_attrs, org_attrs)

      assert user.email == user_attrs.email
      assert user.name == user_attrs.name
      assert org.name == "Test Org"
      assert membership.role == "owner"
      assert membership.user_id == user.id
      assert membership.organization_id == org.id
    end

    test "returns error for invalid user" do
      assert {:error, :user, changeset} =
               Accounts.register_user_with_organization(%{email: "bad"}, %{name: "Org"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "returns error for invalid organization" do
      user_attrs = valid_user_attributes()

      assert {:error, :organization, changeset} =
               Accounts.register_user_with_organization(user_attrs, %{name: ""})

      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "seed_default_role_templates/1" do
    test "seeded templates carry the intended pm/qa/risk overheads, not the schema zeros" do
      %{organization: org} = user_with_organization_fixture()

      seeded = Map.new(Accounts.list_role_templates(org.id), &{&1.abbreviation, &1})
      # Literal anchor so this can't pass vacuously if default_templates/0
      # itself were ever zeroed.
      ba = seeded["BA"]
      assert Decimal.equal?(ba.pm_overhead, Decimal.new(15))
      assert Decimal.equal?(ba.qa_overhead, Decimal.new(10))
      assert Decimal.equal?(ba.risk_buffer, Decimal.new(10))

      for defaults <- RoleTemplate.default_templates() do
        row = Map.fetch!(seeded, defaults.abbreviation)

        for field <- [:pm_overhead, :qa_overhead, :risk_buffer] do
          assert Decimal.equal?(Map.fetch!(row, field), Decimal.new(Map.fetch!(defaults, field))),
                 "#{defaults.abbreviation} #{field}: seeded #{Map.fetch!(row, field)}, " <>
                   "default_templates says #{Map.fetch!(defaults, field)}"
        end
      end
    end
  end

  describe "register_user_and_accept_invite/2 (atomic)" do
    setup do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      invite = invite_fixture(org, inviter, %{email: "invitee@example.com", role: "member"})
      %{org: org, invite: invite}
    end

    test "valid invite: creates user + membership atomically", %{invite: invite} do
      attrs = %{email: "invitee@example.com", name: "Invitee", password: "a_valid_password!"}
      assert {:ok, user} = Accounts.register_user_and_accept_invite(attrs, invite)
      assert user.email == "invitee@example.com"
      assert Organizations.get_user_membership(user.id, invite.organization_id)
    end

    test "email mismatch: no user persisted (rolled back)", %{invite: invite} do
      attrs = %{email: "someone-else@example.com", name: "X", password: "a_valid_password!"}
      assert {:error, :email_mismatch} = Accounts.register_user_and_accept_invite(attrs, invite)
      refute Accounts.get_user_by_email("someone-else@example.com")
    end

    test "invalid user attrs: nothing persisted", %{invite: invite} do
      assert {:error, %Ecto.Changeset{}} =
               Accounts.register_user_and_accept_invite(
                 %{email: "bad", name: "", password: "x"},
                 invite
               )

      refute Accounts.get_user_by_email("bad")
    end
  end

  describe "register_user_and_request_join/2 (atomic)" do
    test "creates user + join request atomically" do
      %{organization: org} = user_with_organization_fixture()
      attrs = %{email: "joiner@example.com", name: "Joiner", password: "a_valid_password!"}
      assert {:ok, user} = Accounts.register_user_and_request_join(attrs, org.id)

      assert Enum.any?(
               Organizations.list_pending_join_requests(org.id),
               &(&1.user_id == user.id)
             )
    end

    test "invalid user attrs: nothing persisted" do
      %{organization: org} = user_with_organization_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Accounts.register_user_and_request_join(
                 %{email: "bad", name: "", password: "x"},
                 org.id
               )

      refute Accounts.get_user_by_email("bad")
    end

    test "invalid org_id: valid user attrs still rolled back (no orphaned user)" do
      attrs = %{email: "orphan@example.com", name: "Orphan", password: "a_valid_password!"}

      assert {:error, %Ecto.Changeset{}} =
               Accounts.register_user_and_request_join(attrs, nil)

      refute Accounts.get_user_by_email("orphan@example.com")
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "returns user with valid credentials" do
      user = user_fixture()
      assert Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end

    test "returns nil with invalid password" do
      user = user_fixture()
      refute Accounts.get_user_by_email_and_password(user.email, "wrong")
    end

    test "returns nil with invalid email" do
      refute Accounts.get_user_by_email_and_password("wrong@example.com", "any")
    end
  end

  describe "list_user_organizations/1" do
    test "returns all organizations for a user" do
      %{user: user, organization: org} = user_with_organization_fixture()
      org2 = organization_fixture()
      membership_fixture(user, org2)

      orgs = Organizations.list_user_organizations(user.id)
      assert length(orgs) == 2
      org_ids = Enum.map(orgs, fn {o, _role} -> o.id end)
      assert org.id in org_ids
      assert org2.id in org_ids
    end
  end

  describe "invites workflow" do
    test "create and accept invite" do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      new_user = user_fixture()

      {:ok, invite} =
        Organizations.create_invite(org.id, %{email: new_user.email, role: "member"}, inviter.id)

      assert invite.token != nil
      assert Accounts.Invite.valid?(invite)

      fetched = Organizations.get_valid_invite_by_token(invite.token)
      assert fetched.id == invite.id

      {:ok, %{membership: membership}} = Organizations.accept_invite(invite, new_user)
      assert membership.user_id == new_user.id
      assert membership.organization_id == org.id
    end

    test "accepting an invite resolves the user's pending join request" do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      new_user = user_fixture()

      {:ok, request} = Organizations.create_join_request(new_user.id, org.id)
      {:ok, invite} = Organizations.create_invite_code(org.id, "member", inviter.id)

      {:ok, %{membership: _}} = Organizations.accept_invite(invite, new_user)

      assert Organizations.list_pending_join_requests(org.id) == []

      resolved = Organizations.get_join_request!(request.id, org.id)
      assert resolved.status == "approved"
      assert resolved.reviewed_by_id == inviter.id
      assert resolved.reviewed_at
    end

    test "accepting an invite while already a member returns :already_member without burning the invite" do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership_fixture(member, org)

      {:ok, invite} = Organizations.create_invite_code(org.id, "member", inviter.id)

      assert {:error, :already_member} = Organizations.accept_invite(invite, member)

      # invite must stay redeemable by someone else
      assert Organizations.get_valid_invite_by_code(invite.code)
    end
  end

  describe "join requests workflow" do
    test "create and approve join request" do
      %{user: admin, organization: org} = user_with_organization_fixture()
      requester = user_fixture()

      {:ok, request} = Organizations.create_join_request(requester.id, org.id)
      assert request.status == "pending"

      {:ok, %{membership: membership}} = Organizations.approve_join_request(request, admin.id)
      assert membership.user_id == requester.id
      assert membership.organization_id == org.id
    end

    test "reject join request" do
      %{user: admin, organization: org} = user_with_organization_fixture()
      requester = user_fixture()

      {:ok, request} = Organizations.create_join_request(requester.id, org.id)
      {:ok, rejected} = Organizations.reject_join_request(request, admin.id)
      assert rejected.status == "rejected"
    end

    test "approve reuses existing membership when requester already joined another way" do
      %{user: admin, organization: org} = user_with_organization_fixture()
      requester = user_fixture()

      {:ok, request} = Organizations.create_join_request(requester.id, org.id)
      # requester became a member meanwhile (e.g. redeemed an invite code) —
      # with an elevated role that approve must not clobber
      existing = membership_fixture(requester, org, "admin")

      assert {:ok, %{membership: membership}} =
               Organizations.approve_join_request(request, admin.id)

      assert membership.id == existing.id
      assert membership.role == "admin"
      assert Organizations.get_join_request!(request.id, org.id).status == "approved"

      assert [_only_one] =
               Organizations.list_organization_members(org.id)
               |> Enum.filter(&(&1.user_id == requester.id))
    end

    test "approve of an already-member does not reset their existing 2FA deadline" do
      %{user: admin, organization: org} = user_with_organization_fixture()
      requester = user_fixture()

      {:ok, request} = Organizations.create_join_request(requester.id, org.id)
      existing = membership_fixture(requester, org)

      {:ok, org} =
        Organizations.update_security_settings(org, %{
          enforce_2fa: true,
          enforce_2fa_grace_period_days: 30
        })

      sentinel = DateTime.utc_now() |> DateTime.add(2 * 86_400) |> DateTime.truncate(:second)

      {:ok, existing} =
        existing |> Ecto.Changeset.change(totp_required_by: sentinel) |> Estimate.Repo.update()

      {:ok, %{membership: membership}} = Organizations.approve_join_request(request, admin.id)

      assert membership.id == existing.id
      assert Organizations.get_user_membership(requester.id, org.id).totp_required_by == sentinel
    end

    test "approve refuses a request that is not pending" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      requester = user_fixture()
      {:ok, jr} = Organizations.create_join_request(requester.id, org.id)
      {:ok, jr} = Organizations.reject_join_request(jr, owner.id)
      assert {:error, :not_pending} = Organizations.approve_join_request(jr, owner.id)
      refute Organizations.get_user_membership(requester.id, org.id)
    end
  end

  describe "Portfolio.add_collaborator/3" do
    test "refuses a user who is not a member of the project's org" do
      %{user: owner} = user_with_organization_fixture()
      project = project_fixture(nil, owner)
      stranger = user_fixture()

      assert {:error, :not_a_member} =
               Portfolio.add_collaborator(project.id, stranger.id, "viewer")

      refute Portfolio.get_collaborator(project.id, stranger.id)
    end
  end

  describe "delete_membership/2 with reassignment" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      member_membership = membership_fixture(member, org)
      customer = customer_fixture(org)
      project = project_fixture(customer, member)

      %{
        owner: owner,
        org: org,
        member: member,
        member_membership: member_membership,
        customer: customer,
        project: project
      }
    end

    test "deletes membership with empty reassignment map", ctx do
      # Add another owner so project isn't orphaned
      Portfolio.add_collaborator(ctx.project.id, ctx.owner.id, "owner")

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, %{})

      assert Repo.get_by(Estimate.Accounts.Membership,
               user_id: ctx.member.id,
               organization_id: ctx.org.id
             ) == nil
    end

    test "reassigns sole-owned project to another member", ctx do
      reassignments = %{ctx.project.id => ctx.owner.id}

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, reassignments)

      # membership deleted
      refute Repo.get_by(Estimate.Accounts.Membership,
               user_id: ctx.member.id,
               organization_id: ctx.org.id
             )

      # old collaborator removed
      refute Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.member.id)

      # new owner assigned
      new_collab =
        Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.owner.id)

      assert new_collab.role == "owner"
    end

    test "upgrades existing collaborator to owner on reassignment", ctx do
      # owner is already a viewer on the project
      Portfolio.add_collaborator(ctx.project.id, ctx.owner.id, "viewer")

      collab = Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.owner.id)
      assert collab.role == "viewer"

      reassignments = %{ctx.project.id => ctx.owner.id}
      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, reassignments)

      updated =
        Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.owner.id)

      assert updated.role == "owner"
    end

    test "reassigns multiple projects at once", ctx do
      customer2 = customer_fixture(ctx.org)
      project2 = project_fixture(customer2, ctx.member)

      reassignments = %{
        ctx.project.id => ctx.owner.id,
        project2.id => ctx.owner.id
      }

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, reassignments)

      assert Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.owner.id).role ==
               "owner"

      assert Repo.get_by(ProjectCollaborator, project_id: project2.id, user_id: ctx.owner.id).role ==
               "owner"
    end

    test "rejects reassignment to non-org member", ctx do
      outsider = user_fixture()
      reassignments = %{ctx.project.id => outsider.id}

      assert {:error, :invalid_member} =
               Organizations.delete_membership(ctx.member_membership, reassignments)

      # membership NOT deleted
      assert Repo.get_by(Estimate.Accounts.Membership,
               user_id: ctx.member.id,
               organization_id: ctx.org.id
             )
    end

    test "rejects reassignment to the removed user", ctx do
      reassignments = %{ctx.project.id => ctx.member.id}

      assert {:error, :self_reassignment} =
               Organizations.delete_membership(ctx.member_membership, reassignments)
    end

    test "rejects reassignment with invalid project id", ctx do
      fake_id = Ecto.UUID.generate()
      # cover the actual sole-owned project too, so this isolates the
      # invalid-project check from the incomplete-reassignment check
      reassignments = %{ctx.project.id => ctx.owner.id, fake_id => ctx.owner.id}

      assert {:error, :invalid_project} =
               Organizations.delete_membership(ctx.member_membership, reassignments)
    end

    test "rejects reassignment with project from another org", ctx do
      # project_fixture/0 creates its own user+org+customer
      other_project = project_fixture()
      # cover the actual sole-owned project too, so this isolates the
      # invalid-project check from the incomplete-reassignment check
      reassignments = %{ctx.project.id => ctx.owner.id, other_project.id => ctx.owner.id}

      assert {:error, :invalid_project} =
               Organizations.delete_membership(ctx.member_membership, reassignments)
    end

    test "delete_membership/2 refuses to orphan sole-owned projects" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      leaver = user_fixture()
      leaver_m = membership_fixture(leaver, org, "member")
      customer = customer_fixture(org)
      project = project_fixture(customer, leaver)

      assert {:error, :incomplete_reassignment} = Organizations.delete_membership(leaver_m, %{})
      # nothing deleted:
      assert Organizations.get_user_membership(leaver.id, org.id)
      assert leaver.id in Enum.map(Portfolio.list_collaborators(project.id), & &1.user_id)

      # a complete map still succeeds:
      assert {:ok, _} =
               Organizations.delete_membership(leaver_m, %{project.id => owner.id})
    end
  end

  describe "delete_membership/2 — MCP API key cleanup" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      {:ok, org} = Organizations.update_mcp_settings(org, %{mcp_enabled: true})
      member = user_fixture()
      member_membership = membership_fixture(member, org)
      {:ok, {plaintext, _key}} = MCP.generate_api_key(member.id, org.id)

      %{
        owner: owner,
        org: org,
        member: member,
        member_membership: member_membership,
        plaintext: plaintext
      }
    end

    test "removing membership deletes the member's key row (not just verify-rejected)", ctx do
      assert MCP.get_api_key(ctx.member.id, ctx.org.id)

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, %{})

      assert MCP.get_api_key(ctx.member.id, ctx.org.id) == nil
      assert {:error, :invalid_key} = MCP.verify_api_key(ctx.plaintext)
    end

    test "re-adding membership does not resurrect the old key: old plaintext stays invalid",
         ctx do
      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, %{})

      membership_fixture(ctx.member, ctx.org)

      assert {:error, :invalid_key} = MCP.verify_api_key(ctx.plaintext)
      assert MCP.get_api_key(ctx.member.id, ctx.org.id) == nil
    end

    test "admin removing ANOTHER member's key succeeds under RLS org-context", ctx do
      # Simulates production: connection role estimate_app, org context = org,
      # user context = the ACTING ADMIN (owner) — not the removed member. The
      # mcp_api_keys own-key policy (user_id = current_user_id()) would block
      # a plain delete here; the fix must bypass it via Repo.without_rls.
      setup_rls(ctx.org.id, ctx.owner.id)

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, %{})

      assert Repo.without_rls(fn ->
               Repo.get_by(MCP.APIKey, user_id: ctx.member.id, organization_id: ctx.org.id)
             end) == nil
    end

    test "delete_membership also removes the member's OAuth tokens and codes", ctx do
      redirect_uri = "https://claude.ai/api/mcp/auth_callback"
      resource = "http://localhost:4000/mcp"

      {:ok, client} = OAuth.register_client(%{"redirect_uris" => [redirect_uri]})

      {:ok, unused_code} =
        OAuth.create_code(%{
          client_id: client.id,
          user_id: ctx.member.id,
          organization_id: ctx.org.id,
          redirect_uri: redirect_uri,
          code_challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
          resource: resource
        })

      {:ok, code} =
        OAuth.create_code(%{
          client_id: client.id,
          user_id: ctx.member.id,
          organization_id: ctx.org.id,
          redirect_uri: redirect_uri,
          code_challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
          resource: resource
        })

      assert {:ok, %{access_token: access_token}} =
               OAuth.exchange_code(code, %{
                 client_id: client.id,
                 redirect_uri: redirect_uri,
                 code_verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
                 resource: resource
               })

      assert {:ok, _} = Organizations.delete_membership(ctx.member_membership, %{})

      assert {:error, :invalid_key} = OAuth.verify_access_token(access_token)

      assert {:error, :invalid_grant} =
               OAuth.exchange_code(unused_code, %{
                 client_id: client.id,
                 redirect_uri: redirect_uri,
                 code_verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
                 resource: resource
               })
    end
  end

  describe "manageable_member?/2" do
    test "false for an owner, false for self, true for another member" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      owner_m = Organizations.get_user_membership(owner.id, org.id)
      member = user_fixture()
      member_m = membership_fixture(member, org, "member")

      refute Organizations.manageable_member?(owner_m, owner.id)
      refute Organizations.manageable_member?(member_m, member.id)
      assert Organizations.manageable_member?(member_m, owner.id)
      refute Organizations.manageable_member?(nil, owner.id)
    end
  end

  describe "list_sole_owned_projects/2" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      customer = customer_fixture(org)
      %{owner: owner, org: org, customer: customer}
    end

    test "returns projects where user is sole owner", ctx do
      project = project_fixture(ctx.customer, ctx.owner)

      results = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
      assert [{returned, _count}] = results
      assert returned.id == project.id
    end

    test "excludes co-owned projects", ctx do
      project = project_fixture(ctx.customer, ctx.owner)
      other_member = user_fixture()
      membership_fixture(other_member, ctx.org)
      Portfolio.add_collaborator(project.id, other_member.id, "owner")

      results = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
      assert results == []
    end

    test "returns estimation count per project", ctx do
      import Estimate.EstimationEngineFixtures

      project = project_fixture(ctx.customer, ctx.owner)
      estimation_fixture(project)
      estimation_fixture(project)

      assert [{_project, 2}] = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
    end

    test "returns zero count when no estimations", ctx do
      _project = project_fixture(ctx.customer, ctx.owner)

      assert [{_project, 0}] = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
    end

    test "preloads customer", ctx do
      _project = project_fixture(ctx.customer, ctx.owner)

      assert [{project, _}] = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
      assert project.customer.id == ctx.customer.id
    end

    test "excludes projects from other orgs", ctx do
      _project = project_fixture(ctx.customer, ctx.owner)

      # project in a completely separate org
      _other_project = project_fixture()

      results = Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id)
      assert length(results) == 1
    end

    test "returns empty when user owns nothing", ctx do
      assert Portfolio.list_sole_owned_projects(ctx.owner.id, ctx.org.id) == []
    end
  end

  describe "update_user_password/3 — OAuth grant revocation" do
    test "changing the password revokes OAuth grants", %{} do
      %{user: user, organization: org} = user_with_organization_fixture()
      {:ok, org} = Organizations.update_mcp_settings(org, %{mcp_enabled: true})

      {:ok, client} =
        OAuth.register_client(%{
          "client_name" => "C",
          "redirect_uris" => ["https://claude.ai/cb"]
        })

      {:ok, code} =
        OAuth.create_code(%{
          client_id: client.id,
          user_id: user.id,
          organization_id: org.id,
          redirect_uri: "https://claude.ai/cb",
          code_challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
          resource: "http://localhost:4000/mcp"
        })

      {:ok, tokens} =
        OAuth.exchange_code(code, %{
          client_id: client.id,
          redirect_uri: "https://claude.ai/cb",
          code_verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
          resource: "http://localhost:4000/mcp"
        })

      {:ok, _} =
        Accounts.update_user_password(user, valid_user_password(), %{
          "password" => "new long password 123",
          "password_confirmation" => "new long password 123"
        })

      assert {:error, :invalid_key} = OAuth.verify_access_token(tokens.access_token)
    end
  end
end
