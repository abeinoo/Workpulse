require "rails_helper"

# P3 (2026-11-28): the inventory permissions are described as they actually
# work, in English and Arabic. Each contract below is tied to the behaviour
# it describes (the workflow services / models), so a change in one side
# shows up here. Keys, scopes and authorization are untouched by P3.
RSpec.describe "Inventory permission terminology (P3)" do
  include PermissionRolesHelper

  let(:inventory) { PermissionRole::PERMISSION_GROUPS.values_at(:inventory, :stock_issues, :stock_transfers).flatten }
  let(:scoped)    { inventory & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS }

  def name(perm, locale = :en) = I18n.t("admin.permission_roles.permissions.#{perm}", locale: locale)
  def desc(perm, locale = :en) = I18n.t("admin.permission_roles.permission_descriptions.#{perm}", locale: locale)

  it "keeps the inventory permission keys exactly as they were (P3 changes wording only)" do
    expect(inventory).to eq(%w[
      manage_inventory view_inventory_reports view_stock_valuation view_warehouses manage_warehouses view_products view_suppliers
      manage_suppliers manage_products view_goods_receipts create_goods_receipts approve_goods_receipts confirm_goods_receipts
      void_goods_receipts manage_stock_transfers view_stock_adjustments manage_stock_counts post_stock_counts
      view_stock_count_reports view_purchase_requests create_purchase_requests approve_purchase_requests
      manage_purchase_request_advances confirm_purchase_request_advances
      view_stock_issues create_stock_issues approve_stock_issues confirm_stock_issues cancel_stock_issues void_stock_issues
      quick_issue_stock
      view_stock_transfers create_stock_transfers approve_stock_transfers edit_pending_stock_transfers reject_stock_transfers
      cancel_stock_transfers dispatch_stock_transfers receive_stock_transfers resolve_stock_transfer_discrepancies
      self_approve_stock_transfers
    ])
  end

  it "names and describes every inventory permission in English and Arabic" do
    inventory.each do |perm|
      %i[en ar].each do |locale|
        expect(I18n.exists?("admin.permission_roles.permissions.#{perm}", locale)).to be(true), "#{locale} name #{perm}"
        expect(I18n.exists?("admin.permission_roles.permission_descriptions.#{perm}", locale)).to be(true), "#{locale} description #{perm}"
        expect(desc(perm, locale)).not_to include(perm), "#{locale} #{perm}: raw key in the description"
      end
    end
  end

  it "says, for every warehouse-scoped permission, that it works in ITS OWN scope — never a vague 'warehouses you can access'" do
    scoped.each do |perm|
      expect(desc(perm)).to include("this permission's own scope"), "en #{perm}"
      expect(desc(perm, :ar)).to include("نطاق هذه الصلاحية"), "ar #{perm}"
    end
    vague_en = [ "warehouses you can access", "available warehouses", "warehouses available to you" ]
    vague_ar = [ "المصرّح لك بها", "يمكنك الوصول إليها", "المتاحة لك" ]
    inventory.each do |perm|
      vague_en.each { |phrase| expect(desc(perm)).not_to include(phrase), "en #{perm}: #{phrase}" }
      vague_ar.each { |phrase| expect(desc(perm, :ar)).not_to include(phrase), "ar #{perm}: #{phrase}" }
    end
  end

  it "says the catalogue permissions have no warehouse scope" do
    (inventory - scoped).each do |perm|
      expect(desc(perm)).to include("not limited by a warehouse scope"), perm
      expect(desc(perm, :ar)).to include("دون نطاق مستودعات"), perm
    end
  end

  describe "stock transfers follow the transit workflow (approval → awaiting dispatch → dispatch → receive)" do
    it "creates every new transfer via transit — so approval releases it for dispatch and moves nothing" do
      expect(File.read(Rails.root.join("app/services/inventory/stock_transfer_draft_service.rb"))).to include('transfer.posting_mode = "via_transit"')
      expect(name(:approve_stock_transfers)).to eq("Approve Stock Transfers")
      expect(name(:approve_stock_transfers, :ar)).to eq("اعتماد تحويلات المخزون")
      expect(desc(:approve_stock_transfers)).to include("releasing it for dispatch", "no stock moves until it is dispatched and received")
      expect(desc(:approve_stock_transfers)).not_to include("posts the stock movement out of the source and into the destination")
      expect(desc(:create_stock_transfers)).to include("nothing moves until the transfer is dispatched")
    end

    it "describes cancellation up to dispatch, as StockTransfer allows" do
      expect(StockTransfer::CANCELLABLE_STATUSES).to include("awaiting_dispatch")
      expect(desc(:cancel_stock_transfers)).to include("approved but not yet dispatched")
      expect(desc(:cancel_stock_transfers, :ar)).to include("معتمد لم يُرسَل بعد")
    end

    it "names the warehouse each stage needs: dispatch the source, receive the destination, the rest both" do
      expect(desc(:dispatch_stock_transfers)).to include("The source warehouse must be in this permission's own scope")
      expect(desc(:receive_stock_transfers)).to include("The destination warehouse must be in this permission's own scope")
      %i[create_stock_transfers approve_stock_transfers edit_pending_stock_transfers reject_stock_transfers cancel_stock_transfers
         resolve_stock_transfer_discrepancies].each do |perm|
        expect(desc(perm)).to include("Both warehouses must be in this permission's own scope"), perm
      end
    end
  end

  describe "goods receipts: approval is the financial event, receiving is the inventory event" do
    it "says approval pays (custody / cash / bank) and allows later payments — not that it moves no money" do
      expect(File.read(Rails.root.join("app/services/inventory/goods_receipt_approval.rb"))).to include("Approval — not confirmation/receiving — is the financial event")
      expect(desc(:approve_goods_receipts)).to include("financial event", "custody", "later payments")
      expect(desc(:approve_goods_receipts)).not_to include("does not post stock or move money")
      expect(desc(:approve_goods_receipts, :ar)).to include("الحدث المالي", "عهدة", "دفعات لاحقة")
    end

    it "says receiving posts stock and moves no money" do
      expect(File.read(Rails.root.join("app/services/inventory/goods_receipt_confirmation_service.rb"))).to include("never touches custody balances")
      expect(desc(:confirm_goods_receipts)).to include("posts its stock", "Moves no money")
      expect(desc(:confirm_goods_receipts)).not_to include("deducts")
      expect(desc(:confirm_goods_receipts, :ar)).to include("لا تحرك أموالًا")
    end

    it "says void covers approved-but-unreceived and received receipts and reverses their payments" do
      expect(File.read(Rails.root.join("app/services/inventory/goods_receipt_voider.rb"))).to include("approved but\n  # not yet confirmed")
      expect(desc(:void_goods_receipts)).to include("approved or confirmed", "every payment still in effect", "reverse a single recorded payment")
      expect(desc(:void_goods_receipts, :ar)).to include("معتمد أو مؤكد", "عكس دفعة واحدة")
    end
  end

  # Decision 2026-12-02: source warehouse and beneficiary branch are separate;
  # Inventory::IssueAttribution is THE rule, and the description says what it does.
  it "describes a stock issue's beneficiary as Inventory::IssueAttribution resolves it" do
    rule = File.read(Rails.root.join("app/services/inventory/issue_attribution.rb"))
    expect(rule).to include("→ warehouse_owner: the warehouse's owning branch, always",
                            "→ beneficiary: an ACTIVE branch of the actor's business (any type)",
                            "→ unallocated: chosen explicitly, with a non-blank reason",
                            "Naming a branch grants nothing")
    expect(desc(:create_stock_issues)).to include("branch's own warehouse is charged to that branch",
                                                  "central warehouse names its beneficiary branch",
                                                  "granting no access to it", "Unallocated with a reason")
    expect(desc(:create_stock_issues)).not_to include("the consuming branch is the warehouse's branch", "primary or assigned branches")
    expect(desc(:create_stock_issues, :ar)).to include("يُحمَّل على ذلك الفرع", "الفرع المستفيد", "دون منح أي صلاحية عليه",
                                                       "«غير مخصص» مع ذكر السبب")
    expect(desc(:create_stock_issues, :ar)).not_to include("والفرع المستهلك هو فرع المستودع")
  end

  # P5.2 (2026-11-28): the fallbacks the P5 audit verified are disclosed.
  describe "fallbacks and the one-permission transfer rule (P5.2)" do
    it "says manage_inventory is a transitional umbrella that also grants Quick Issue (company setting permitting)" do
      expect(Inventory::StockIssueAuthorization::TRANSITIONAL_UMBRELLA).to eq("manage_inventory")
      expect(desc(:manage_inventory)).to include("Transitional umbrella", "including Quick Issue, when the company setting allows it")
      expect(desc(:manage_inventory, :ar)).to include("انتقالية", "بما فيها الصرف المخزني متى سمح إعداد الشركة بذلك")
    end

    it "says view_stock_transfers is not the only way to see transfers (Manage Inventory / Manage Stock Transfers)" do
      expect(Inventory::StockTransferAuthorization::LEGACY_PERMISSIONS[:view]).to eq(%w[manage_inventory manage_stock_transfers])
      # 2026-11-29: View Inventory is retired — named to admins nowhere.
      expect(desc(:view_stock_transfers)).to include("also be visible through Manage Inventory or Manage Stock Transfers")
      expect(desc(:view_stock_transfers, :ar)).to include("إدارة المخزون أو إدارة تحويلات المخزون")
    end

    it "says both ends must be covered by ONE permission, as WarehouseReach.permits_together? enforces" do
      expect(Inventory::WarehouseReach).to respond_to(:permits_together?)
      %i[approve_stock_transfers edit_pending_stock_transfers reject_stock_transfers cancel_stock_transfers
         resolve_stock_transfer_discrepancies].each do |perm|
        expect(desc(perm)).to include("warehouses given by your other permissions don't count"), perm
        expect(desc(perm, :ar)).to include("ولا تُحتسب المستودعات الممنوحة بصلاحياتك الأخرى"), perm
      end
      expect(Inventory::WarehousePermissions.transfer(:create)).to contain_exactly("create_stock_transfers", "manage_inventory", "manage_stock_transfers")
      expect(desc(:create_stock_transfers)).to include("one other permission that can create transfers", "never combined")
      expect(desc(:create_stock_transfers, :ar)).to include("ولا تُجمع مستودعات صلاحيتين مختلفتين")
      %i[manage_inventory manage_stock_transfers].each { expect(desc(_1)).to include("both warehouses must be in it"), _1 }
    end
  end

  describe "capability badges" do
    it "labels posting permissions as Post stock, not Approve" do
      expect(permission_capability(:confirm_goods_receipts)).to eq(:post)
      expect(permission_capability(:confirm_stock_issues)).to eq(:post)
      expect(permission_capability(:resolve_stock_transfer_discrepancies)).to eq(:post)
      expect(permission_capability(:confirm_purchase_request_advances)).to eq(:operate) # reverses / cancels advances
      expect(I18n.t("admin.permission_roles.capabilities.post")).to eq("Post stock")
      expect(I18n.t("admin.permission_roles.capabilities.post", locale: :ar)).to eq("ترحيل مخزون")
    end

    it "keeps approval permissions as Approve" do
      %i[approve_goods_receipts approve_stock_issues approve_stock_transfers reject_stock_transfers approve_purchase_requests
         post_stock_counts].each { expect(permission_capability(_1)).to eq(:approve), _1 }
    end

    it "gives every inventory permission a capability with an English and Arabic label" do
      inventory.each do |perm|
        capability = permission_capability(perm)
        %i[en ar].each { |locale| expect(I18n.exists?("admin.permission_roles.capabilities.#{capability}", locale)).to be(true), "#{perm} #{locale}" }
      end
    end
  end
end
