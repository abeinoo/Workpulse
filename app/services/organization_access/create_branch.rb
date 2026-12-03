module OrganizationAccess
  # Creates a Location (Branch) of the actor's business from the Location
  # form. Creating a location never creates a warehouse AUTOMATICALLY
  # (Locations redesign, 2026-12-03 — the per-branch provisioning of
  # 2026-12-02 is retired): the location may optionally be associated with an
  # existing warehouse, or with a new one the user explicitly asks to create
  # (the only place warehouses are created), through the
  # OrganizationAccess::LocationWarehouse contract, in the same transaction — the location, its POS terminals and the association commit
  # together or not at all. (Association grants nobody access to it.)
  #
  # Lock order: business row first (FOR NO KEY UPDATE — it serializes with the
  # other branch lifecycle services, which lock the business FOR UPDATE, without
  # blocking unrelated inserts that only reference the business), then the
  # association's warehouse rows. Authorization: BranchPolicy#create?.
  class CreateBranch
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    LOCK = "FOR NO KEY UPDATE".freeze
    # warehouse_option_id when the form did not send the associated-warehouse
    # field: the association is left as it is.
    KEEP = Object.new.freeze

    # warehouse_option_id: the Location's optional associated warehouse — ""
    # none, an id, LocationWarehouse::NEW_OPTION (create one for this location,
    # named new_warehouse_name or the default), or KEEP
    # (OrganizationAccess::LocationWarehouse). Saved in this transaction; a
    # refusal rolls the whole location back.
    def initialize(actor:, attributes:, terminal_rows: nil, warehouse_option_id: KEEP, new_warehouse_name: nil)
      @actor         = actor
      @attributes    = attributes
      @terminal_rows = terminal_rows
      @warehouse_option_id = warehouse_option_id
      @new_warehouse_name  = new_warehouse_name
    end

    def call
      branch  = nil
      outcome = nil
      ActiveRecord::Base.transaction do
        business = Business.lock(LOCK).find(@actor.business_id)
        branch   = business.branches.build
        next outcome = Result.new(ok: false, record: branch, error: :not_authorized) unless BranchPolicy.new(@actor, branch).create?
        next outcome = Result.new(ok: false, record: branch, error: :invalid) unless
          BranchFormAssignment.assign(branch: branch, attributes: @attributes, terminal_rows: @terminal_rows)

        unless branch.save
          outcome = Result.new(ok: false, record: branch, error: :invalid)
          raise ActiveRecord::Rollback
        end

        unless @warehouse_option_id.equal?(KEEP)
          LocationWarehouse.associate!(branch: branch, option_id: @warehouse_option_id, actor: @actor,
                                       new_warehouse_name: @new_warehouse_name)
        end
        outcome = Result.new(ok: true, record: branch)
      end
      outcome
    rescue LocationWarehouse::Failed => e
      branch.errors.add(:base, e.message)
      Result.new(ok: false, record: branch, error: :invalid)
    end
  end
end
