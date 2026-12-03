namespace :inventory do
  desc <<~DESC
    Normalize goods receipts that were cancelled/voided while their approval was
    still undecided (draft / pending_approval) — they show "awaiting approval"
    next to a "voided" receiving status. Moves approval_status → cancelled (the
    same transition Inventory::GoodsReceiptVoider now performs), one audit row
    each. Nothing else on the receipt changes.

    DRY RUN BY DEFAULT — lists the affected receipts and writes nothing.

    Options (all via ENV):
      APPLY=1          Actually write the changes.
      BUSINESS_ID=42   Restrict to one business.
      ACTOR_ID=7       Audit-log actor. Defaults to the user who voided each receipt.

    Usage:
      bin/rails inventory:normalize_cancelled_goods_receipt_approvals
      bin/rails inventory:normalize_cancelled_goods_receipt_approvals APPLY=1 ACTOR_ID=7
  DESC
  task normalize_cancelled_goods_receipt_approvals: :environment do
    apply  = ENV["APPLY"] == "1"
    actor  = ENV["ACTOR_ID"].presence && User.find(ENV["ACTOR_ID"])
    result = Inventory::GoodsReceiptCancelledApprovalNormalizer
               .new(apply: apply, business_id: ENV["BUSINESS_ID"].presence, actor: actor).call

    puts "[#{apply ? "APPLY" : "DRY RUN"}] #{result.candidates.size} voided goods receipt(s) with an undecided approval status:"
    result.candidates.each do |r|
      puts "  ##{r.id} #{r.receipt_number} business=#{r.business_id} approval=#{r.approval_status_before_type_cast} " \
           "status=#{r.status} voided_at=#{r.voided_at&.iso8601} reason=#{r.void_reason.inspect}"
    end
    puts "---"
    if apply
      puts "Updated: #{result.updated.size}"
      result.failed.each { |r, msg| puts "  FAILED ##{r.id} #{r.receipt_number}: #{msg}" }
    else
      puts "Nothing written. Re-run with APPLY=1 to apply."
    end
  end

  desc <<~DESC
    Report (product, warehouse) pairs whose approved-but-not-yet-issued stock
    issues reserve more than is physically on hand — the issues that can't be
    confirmed until stock is received or one of them is cancelled (see
    Inventory::StockAvailability). Also lists issues pending approval that
    couldn't be approved right now.

    READ-ONLY — never writes anything.

    Options (via ENV):
      BUSINESS_ID=42   Restrict to one business.

    Usage:
      bin/rails inventory:reservation_audit
  DESC
  task reservation_audit: :environment do
    scope = StockIssue.active.where(status: %w[approved pending_approval]).includes(:warehouse, items: :product)
    scope = scope.where(business_id: ENV["BUSINESS_ID"]) if ENV["BUSINESS_ID"].present?
    issues = scope.order(:id).to_a
    fmt = ->(q) { Inventory::StockAvailability.format_quantity(q) }

    over = issues.select(&:approved?).group_by(&:warehouse_id).flat_map do |warehouse_id, approved|
      product_ids = approved.flat_map { |i| i.items.map(&:product_id) }.uniq
      on_hand  = Inventory::StockAvailability.on_hand_by(warehouse_ids: warehouse_id, product_ids: product_ids)
      reserved = Inventory::StockAvailability.reserved_by(warehouse_ids: warehouse_id, product_ids: product_ids)
      product_ids.filter_map do |product_id|
        key = [ warehouse_id, product_id ]
        next if reserved[key].to_d <= on_hand[key].to_d

        holders = approved.select { |i| i.items.any? { |item| item.product_id == product_id } }
        product = holders.first.items.find { |item| item.product_id == product_id }.product
        "  business=#{holders.first.business_id} warehouse=#{holders.first.warehouse.name} product=#{product.sku} #{product.name} " \
          "on_hand=#{fmt.(on_hand[key].to_d)} reserved=#{fmt.(reserved[key].to_d)} issues=#{holders.map(&:issue_number).join(",")}"
      end
    end
    puts "#{issues.count(&:approved?)} approved-unissued issue(s); #{over.size} over-committed product/warehouse pair(s):"
    puts over

    blocked = Inventory::StockAvailability.unfulfillable_issue_ids(issues.select(&:pending_approval?))
    puts "#{issues.count(&:pending_approval?)} issue(s) pending approval; #{blocked.size} can't be approved right now:"
    issues.select { |i| blocked.include?(i.id) }.each { |i| puts "  #{i.issue_number} business=#{i.business_id}" }
  end

  desc <<~DESC
    Branch warehouse rollout, step 1 (READ-ONLY) — every UNCLASSIFIED warehouse
    of the actor's business, with its stock, history and the active branches
    without a warehouse whose name it matches (Inventory::WarehouseClassificationPlan).
    Writes nothing. Each one is then classified by a person — to its branch when
    it is that branch's physical site, otherwise as central — through the
    Warehouses page (Classify, with a reason; audited). Ambiguous or unmatched
    warehouses are never guessed. See docs/inventory/branch_warehouse_rollout.md.

      bin/rails inventory:warehouse_classification_plan ACTOR_ID=12
  DESC
  task warehouse_classification_plan: :environment do
    actor = User.find(Integer(ENV.fetch("ACTOR_ID")))
    begin
      entries = Inventory::WarehouseClassificationPlan.new(actor: actor).entries
    rescue Inventory::WarehouseClassificationPlan::Refused => e
      abort e.message
    end

    puts "Unclassified warehouses — classification plan (actor ##{actor.id}, business ##{actor.business_id}) — READ-ONLY"
    puts "  none — every warehouse is classified" if entries.empty?
    entries.each do |e|
      puts format("  %-17s warehouse=%-6d on_hand=%-10s movements=%-6d other_records=%-3d %s",
                  e.status, e.warehouse_id, e.on_hand_quantity.to_d.to_s("F"), e.movement_count, e.document_count, e.warehouse_name)
      e.candidates.each { |c| puts format("      candidate branch=%-6d %-12s %s", c.id, c.branch_type, c.name) }
      puts "      → #{e.reason}"
    end
    puts "NOTHING WAS WRITTEN."
  end
end
