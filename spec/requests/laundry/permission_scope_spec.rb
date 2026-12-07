require "rails_helper"

# Laundry's branch-scoped permissions (2026-12-06): resolved only from the
# permission's branch scope on the role (OrganizationAccess::BranchAccess).
# Shift-assigned laundry / floor staff reach their branch through the Current
# Shift Branch scope; there are no branch / area manager assignments.
RSpec.describe "Laundry permission scope resolution", type: :request do
  let(:business)  { create(:business) }
  let!(:branch_a) { create(:branch, business: business, branch_type: "sales", name: "Branch A") }
  let!(:branch_b) { create(:branch, business: business, branch_type: "sales", name: "Branch B") }
  let!(:branch_c) { create(:branch, business: business, branch_type: "sales", name: "Branch C") }
  let(:hour_based_shift) { create(:shift, :hour_based, business: business) }

  before { business.towel_types.create!(name: "Bath Towel") }

  def role_with(scope, perms: %w[view_towel_balances])
    business.permission_roles.create!(
      name: "R-#{SecureRandom.hex(4)}", permissions: perms,
      permission_scopes: perms.index_with { scope }
    )
  end

  # A Receptionist: purely shift-assigned — the profile the original bug report described.
  def receptionist(scope, branches: [], perms: %w[view_towel_balances])
    role = role_with(scope, perms: perms)
    user = create(:user, business: business)
    user.update_column(:permission_role_id, role.id)
    Array(branches).each { |b| create(:shift_assignment, user: user, branch: b, shift: hour_based_shift) }
    User.find(user.id)
  end

  describe "Current Shift Branch" do
    it "resolves the user's branch from their applicable shift and shows only that branch's data" do
      sign_in receptionist("current_shift_branch", branches: [ branch_a ])

      get laundry_towel_transfers_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(branch_a.name)
      expect(response.body).not_to include(branch_b.name)
      expect(response.body).not_to include(branch_c.name)
    end

    it "sees no branch without any applicable shift" do
      sign_in receptionist("current_shift_branch")

      get laundry_towel_transfers_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(branch_a.name, branch_b.name, branch_c.name)
    end

    it "excludes an expired shift assignment" do
      user = receptionist("current_shift_branch")
      create(:shift_assignment, user: user, branch: branch_a, shift: hour_based_shift,
             effective_from: 6.months.ago.to_date, effective_to: 1.month.ago.to_date)
      sign_in user

      get laundry_towel_transfers_path

      expect(response.body).not_to include(branch_a.name)
    end
  end

  describe "Selected Branches" do
    it "shows exactly the selected branches, whatever the shift assignments" do
      user = receptionist("selected_branches", branches: [ branch_c ])
      manage_branch!(user, branch_a, branch_b)
      sign_in user

      get laundry_towel_transfers_path

      expect(response.body).to include(branch_a.name, branch_b.name)
      expect(response.body).not_to include(branch_c.name)
    end

    it "an empty selection shows no branch" do
      sign_in receptionist("selected_branches", branches: [ branch_a ])

      get laundry_towel_transfers_path

      expect(response.body).not_to include(branch_a.name, branch_b.name, branch_c.name)
    end
  end

  describe "All Branches" do
    it "shows every branch in the business regardless of shift assignment" do
      sign_in receptionist("all_branches", branches: [ branch_a ])

      get laundry_towel_transfers_path

      expect(response.body).to include(branch_a.name, branch_b.name, branch_c.name)
    end
  end

  describe "consistency across Laundry controllers and policies" do
    let(:transfer_perms) { %w[view_towel_balances create_towel_transfers] }

    it "TowelTransfersController's new-form branch selector respects the Current Shift Branch" do
      sign_in receptionist("current_shift_branch", branches: [ branch_a ], perms: transfer_perms)

      get new_laundry_towel_transfer_path

      expect(response.body).to include(branch_a.name)
      expect(response.body).not_to include(branch_b.name)
    end

    def transfer_from(source)
      laundry_branch = create(:branch, business: business, branch_type: "laundry")
      business.towel_transfers.create!(
        source_branch: source, destination_branch: laundry_branch, towel_status: "dirty",
        items: [ TowelTransferItem.new(towel_type: business.towel_types.first, declared_quantity: 10) ]
      )
    end

    it "TowelTransferPolicy denies dispatch when the user's shift branch is not the transfer's source" do
      transfer = transfer_from(branch_a)
      user = receptionist("current_shift_branch", branches: [ branch_b ], perms: transfer_perms)

      expect(TowelTransferPolicy.new(user, transfer).dispatch?).to be(false)
    end

    it "TowelTransferPolicy allows dispatch when the user's shift branch is the transfer's source" do
      transfer = transfer_from(branch_a)
      user = receptionist("current_shift_branch", branches: [ branch_a ], perms: transfer_perms)

      expect(TowelTransferPolicy.new(user, transfer).dispatch?).to be(true)
    end
  end
end
