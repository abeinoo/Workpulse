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

  namespace :location_warehouses do
    desc <<~DESC
      Locations redesign — READ-ONLY plan of the optional Location ↔ Warehouse
      association for the actor's own business (no other business is shown):
      every location with its type, owned warehouse, associated warehouse,
      the ONE proposal (associate the warehouse it already owns), stock on hand,
      movement count and why anything needs manual review; then the warehouses
      no location owns or is associated with. Writes nothing.

        ACTOR_ID   an active user of the business who manages locations

        bin/rails inventory:location_warehouses:plan ACTOR_ID=12

      See docs/inventory/location_warehouse_rollout.md.
    DESC
    task plan: :environment do
      actor = User.find_by(id: ENV["ACTOR_ID"]) or abort "ACTOR_ID is required (an active user who manages locations)"
      plan  = Inventory::LocationWarehouseAssociationPlan.new(actor: actor)

      puts "Location ↔ warehouse association plan — business ##{plan.business.id} (actor ##{actor.id}) — READ-ONLY"
      plan.entries.each do |e|
        w = e.proposed || e.associated || e.owned
        puts format("  %-22s location=%-6d %-12s %-8s owned=%-28s associated=%-28s on_hand=%-10s movements=%-6d %s",
                    e.status, e.location.id, e.location.branch_type, e.location.active? ? "active" : "inactive",
                    e.owned ? "#{e.owned.name} (##{e.owned.id})" : "-", e.associated ? "#{e.associated.name} (##{e.associated.id})" : "-",
                    w ? e.on_hand.to_d.to_s("F") : "-", e.movement_count, e.location.name)
        puts "      → #{e.reason}"
        e.legacy_candidates.each { |c| puts "      retired supply link: #{c.name} (##{c.id}) — hint only" }
      end
      puts "Warehouses no location owns or is associated with (manual review; never proposed by name):"
      plan.unattached.each do |u|
        puts format("  warehouse=%-6d kind=%-13s %-8s on_hand=%-10s movements=%-6d %s%s",
                    u.warehouse.id, u.warehouse.kind || "unclassified", u.warehouse.status, u.on_hand.to_d.to_s("F"),
                    u.movement_count, u.warehouse.name,
                    u.legacy_location_ids.any? ? " (retired supply links: locations #{u.legacy_location_ids.join(', ')})" : "")
      end
      counts = plan.entries.group_by(&:status).transform_values(&:size)
      puts "Summary: #{counts.map { |k, v| "#{k}=#{v}" }.join(' ')}"
      puts "NOTHING WAS WRITTEN."
    end

    desc <<~DESC
      P0 — link legacy warehouses to Locations from EXPLICIT pairs only
      (decision Q3; docs/architecture/warehouse-location-canonical-link.md).
      Every pair is typed and approved; nothing is inferred from names or
      ownership. Each pair must be the read-only plan's own proposal, or also be
      listed in MANUAL_PAIRS (separately approved). An existing association is
      never overwritten; a pair already linked is reported and skipped.

      DRY RUN unless EXECUTE=1 exactly: prints each pair's review and writes
      nothing. With EXECUTE=1 the whole batch is ONE transaction: business,
      Locations and warehouses locked, the actor re-authorized and every pair
      re-checked under the locks, then each pair linked through
      Inventory::LocationWarehouseAssociation (fail-closed audit
      associate_location, source rollout_pairs). Any refusal or failure rolls
      the whole batch back — every pair is linked, or none. Only
      warehouses.associated_branch_id is written. Exits 1 if anything is
      refused or fails.

      ACTOR_ID must be the person who approved this rollout: the task checks
      that user's authority and records their name, but it cannot verify who
      is operating the shell.

        ACTOR_ID               an active user of the business who manages locations
        APPROVED_BUSINESS_IDS  comma-separated; must include the actor's business
        PAIRS                  location_id:warehouse_id,… (required)
        MANUAL_PAIRS           pairs (also in PAIRS) approved although the plan does not propose them
        EXECUTE=1              actually link

        bin/rails inventory:location_warehouses:apply ACTOR_ID=12 APPROVED_BUSINESS_IDS=2 PAIRS=3:2,4:3,5:4
        bin/rails inventory:location_warehouses:apply ACTOR_ID=12 APPROVED_BUSINESS_IDS=2 PAIRS=3:2,4:3,5:4 EXECUTE=1

      Never run by a migration, a deploy or a job. See docs/inventory/location_warehouse_rollout.md.
    DESC
    task apply: :environment do
      abort "LOCATION_IDS is retired: name every link explicitly with PAIRS=location_id:warehouse_id,… — nothing was written" if ENV.key?("LOCATION_IDS")
      actor = User.find_by(id: ENV["ACTOR_ID"]) or abort "ACTOR_ID is required (an active user who manages locations) — nothing was written"

      begin
        rollout = Inventory::LocationWarehousePairRollout.new(actor: actor, pairs: ENV["PAIRS"], manual_pairs: ENV["MANUAL_PAIRS"],
                                                              approved_business_ids: ENV["APPROVED_BUSINESS_IDS"])
      rescue Inventory::LocationWarehousePairRollout::InputError, Inventory::LocationWarehouseAssociationPlan::Refused => e
        abort "#{e.message} — nothing was written"
      end

      print_line = lambda do |line|
        puts format("  %-19s pair=%-12s location=%-30s warehouse=%-36s %s%s", line.status, line.pair.to_s,
                    line.location_name || "-", line.warehouse_name || "-", line.reason, line.manual ? " [MANUAL_PAIRS]" : "")
      end

      puts "Location ↔ warehouse explicit pairs — business ##{rollout.business.id} (actor ##{actor.id})"
      unless ENV["EXECUTE"] == "1"
        lines = rollout.review
        lines.each(&print_line)
        puts "DRY RUN — nothing was written (EXECUTE=1 to link; every pair must pass)."
        abort "#{lines.count(&:refused?)} pair(s) REFUSED — see above" if lines.any?(&:refused?)
        next
      end

      begin
        lines = rollout.execute!
      rescue Inventory::LocationWarehousePairRollout::BatchFailed => e
        e.lines.each(&print_line)
        abort "ROLLED BACK — #{e.message}"
      rescue Inventory::LocationWarehousePairRollout::InputError => e
        abort "#{e.message} — nothing was written"
      rescue StandardError => e
        # Unexpected: the batch transaction has already rolled back. Reported
        # (not swallowed), then a clean non-zero exit.
        Rails.error.report(e, handled: true, severity: :error, context: { task: "inventory:location_warehouses:apply" })
        abort "UNEXPECTED ERROR (#{e.class}: #{e.message}) — the batch was rolled back and nothing was written, " \
              "unless the error happened while committing: run the same command without EXECUTE=1 to see the actual state"
      end
      lines.each(&print_line)
    end
  end
end
