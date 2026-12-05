class Warehouse < ApplicationRecord
  belongs_to :business
  # The owning branch of a branch warehouse (kind "branch"); nil for a central
  # or not-yet-classified warehouse. Deliberately no inverse association on
  # Branch (Organization & Access) — Inventory looks the warehouse up itself.
  belongs_to :branch, optional: true
  # The Location this warehouse is ASSOCIATED with (Locations redesign,
  # docs/architecture/location-warehouse-association.md): optional, one-to-one,
  # set only by Inventory::LocationWarehouseAssociation. Not ownership (that is
  # kind "branch" + branch above) and never access (Inventory::WarehouseAccess
  # ignores it). The database enforces the same rules (unique index, same
  # business trigger, warehouses_transit_never_associated,
  # warehouses_owned_associated_only_with_owner).
  belongs_to :associated_branch, class_name: "Branch", optional: true

  has_many :goods_receipts,      dependent: :restrict_with_error
  has_many :stock_issues,        dependent: :restrict_with_error
  has_many :inventory_movements, dependent: :restrict_with_error

  STATUSES = %w[active inactive].freeze
  enum :status, { active: "active", inactive: "inactive" }

  # central — owned by no branch; may supply any branch (including Laundry).
  # branch  — the one warehouse of exactly one branch, whatever its type
  #           (every branch has exactly one — 2026-12-02; ownership never
  #           grants access: Inventory::WarehouseAccess decides that).
  # nil     — not yet classified (every warehouse that predates the warehouse
  #           architecture). Classification is an explicit, audited decision
  #           made later, never inferred. The database enforces the same
  #           shape (warehouses_kind_known / warehouses_branch_only_for_branch_kind
  #           / index_warehouses_one_per_branch).
  #
  # transit — the ONE system-managed "In Transit" warehouse of a business
  #           (Stock Transfer redesign, decision D2): dispatched transfer stock
  #           sits here, in the normal movement ledger, until it is received
  #           or resolved — so business totals and the moving average stay
  #           correct during transit. It is never an operational warehouse:
  #           created only by Inventory::TransitWarehouse, always active,
  #           never renamed, assigned, configured, counted, issued from,
  #           received into or chosen on any document, and left out of every
  #           warehouse list (.operational). The database enforces the same
  #           (warehouses_kind_known / warehouses_transit_always_active /
  #           index_warehouses_one_transit_per_business and the
  #           *_operational_warehouse_only triggers).
  #
  # KINDS are the classifiable (operational) kinds only.
  KINDS = %w[central branch].freeze
  TRANSIT_KIND = "transit".freeze
  enum :kind, (KINDS + [ TRANSIT_KIND ]).index_with(&:itself), prefix: true, validate: { allow_nil: true }

  # The stored name of every transit warehouse — a reserved token no ordinary
  # warehouse may use; it is displayed through #display_name.
  TRANSIT_NAME = "__system_transit__".freeze

  validates :name, presence: true, length: { maximum: 120 }
  validates :name, uniqueness: { scope: :business_id, case_sensitive: false }
  validates :branch, presence: { message: :required }, if: :kind_branch?
  validate  :branch_only_for_branch_kind
  validates :branch_id, uniqueness: { message: :already_has_warehouse }, allow_nil: true
  validate  :branch_in_same_business, if: :will_save_change_to_branch_id?
  validates :associated_branch_id, uniqueness: { message: :location_has_warehouse }, allow_nil: true
  validate  :associated_branch_rules, if: :will_save_change_to_associated_branch_id?
  # Structural identity: a warehouse never moves to another business, and once
  # classified its kind and owning branch are fixed — a branch warehouse is
  # never re-parented or turned central, a central one never becomes a branch
  # warehouse through an ordinary update. Classifying a not-yet-classified
  # warehouse (kind nil -> central/branch) is left open for the explicit,
  # audited classification step.
  validate  :structural_identity_unchanged, on: :update
  validate  :transit_name_reserved
  validate  :transit_only_through_provisioning, on: :create
  validate  :transit_never_changes, on: :update
  before_destroy :prevent_transit_destruction

  # Warehouse names are unique per business only through the validation above
  # (the database index is not unique). Two writers checking the same name at
  # once would both pass it, so every save that sets a name first takes a
  # transaction-scoped advisory lock on (business, lower(name)): save runs its
  # validations inside its own transaction, so the lock is held until COMMIT
  # and a competing writer of the same name waits, then validates against the
  # committed row. Taken only inside a transaction (a bare valid? call has no
  # transaction to hold it). Lock order: any business/branch row locks of the
  # caller come first; nothing takes a business or branch lock after this one.
  NAME_LOCK_NAMESPACE = "warehouses.name".freeze
  # The one definition of the lock key: a bind-placeholder template (namespace,
  # business id, name) that PostgreSQL turns into two int4 keys. Both statements
  # below embed this constant template and are parameterized as a whole with
  # sanitize_sql_array, so no value is ever interpolated into SQL text.
  NAME_LOCK_KEY_TEMPLATE = "hashtext(?), hashtext(? || ':' || LOWER(?))".freeze
  NAME_LOCK_KEY_QUERY    = "SELECT #{NAME_LOCK_KEY_TEMPLATE}".freeze
  NAME_LOCK_STATEMENT    = "SELECT pg_advisory_xact_lock(#{NAME_LOCK_KEY_TEMPLATE})".freeze
  before_validation :lock_name_for_uniqueness, if: :name_lock_needed?

  # Product availability: every product is Included by default in every
  # ACTIVE central warehouse and every ACTIVE sales branch warehouse (approved
  # 2026-11-20). A product is left out only by an explicit exclusion (an
  # Inactive availability row). Not included automatically: inactive
  # warehouses, warehouses not classified yet (kind NULL — reviewed
  # separately; an existing row there keeps its state), and the branch
  # warehouse of a non-Sales branch (Laundry, HQ, Maintenance, Warehouse,
  # Other — 2026-12-02: they own a warehouse too, but add the products they
  # stock explicitly; owning a warehouse is not availability).
  def availability_included_by_default?
    return false unless active?
    return true if kind_central?

    kind_branch? && branch.present? && branch.branch_type_sales?
  end

  scope :for_business, ->(business) { where(business: business) }
  scope :ordered,      -> { order(:name) }
  # Every warehouse a user can see, pick, select in a role scope or put a document in
  # — all but the system transit warehouse. Apply it wherever "the
  # warehouses" are meant.
  scope :operational,  -> { where("warehouses.kind IS DISTINCT FROM ?", TRANSIT_KIND) }
  scope :transit,      -> { where(kind: TRANSIT_KIND) }
  scope :associated_with, ->(branch_id) { where(associated_branch_id: branch_id) }

  def transit? = kind_transit?
  def operational? = !transit?

  # The name to show: the transit warehouse's is translated.
  def display_name = transit? ? I18n.t("inventory.transit_warehouse.name") : name

  # Set only by Inventory::TransitWarehouse while it creates the row.
  attr_accessor :system_provisioning

  # The Warehouses page type filter (read-only). Each value maps to the stored
  # kind exactly — never to a name; "unclassified" is kind NULL (warehouses
  # that predate the warehouse architecture). Any other value means all.
  KIND_FILTERS = %w[central branch unclassified].freeze
  scope :unclassified, -> { where(kind: nil) }
  scope :for_kind_filter, lambda { |filter|
    case filter.to_s
    when "central"      then kind_central
    when "branch"       then kind_branch
    when "unclassified" then unclassified
    else all
    end
  }

  # The owning branch, for display: only a branch warehouse's own branch in
  # the same business. An inconsistent link (prevented by the validations and
  # check constraints, but possible if forced) shows no branch at all.
  def owning_branch
    return unless kind_branch? && branch && branch.business_id == business_id

    branch
  end

  # The advisory lock key for a (business, name) pair, as SQL: both halves are
  # computed by PostgreSQL, the name through the same LOWER() the
  # case-insensitive uniqueness validation compares with — so two names the
  # database considers equal always map to the same key (a hash collision
  # between different names only adds serialization; it can never let a
  # duplicate through, the validation still decides). The name is not
  # stripped: the validation does not strip either.
  def self.name_lock_key_sql(business_id, name)
    sanitize_sql_array([ NAME_LOCK_KEY_TEMPLATE, *name_lock_key_binds(business_id, name) ])
  end

  # The bind values for NAME_LOCK_KEY_TEMPLATE, in placeholder order.
  def self.name_lock_key_binds(business_id, name)
    [ NAME_LOCK_NAMESPACE, Integer(business_id).to_s, name.to_s ]
  end

  # [namespace_key, name_key] as PostgreSQL computes them (for verification).
  def self.name_lock_key(business_id, name)
    connection.select_rows(sanitize_sql_array([ NAME_LOCK_KEY_QUERY, *name_lock_key_binds(business_id, name) ]))
              .first.map(&:to_i)
  end

  # The exact statement lock_name_for_uniqueness runs (parameterized).
  def self.name_lock_statement(business_id, name)
    sanitize_sql_array([ NAME_LOCK_STATEMENT, *name_lock_key_binds(business_id, name) ])
  end

  private

  def branch_only_for_branch_kind
    errors.add(:branch, :only_for_branch_warehouse) if branch_id.present? && !kind_branch?
  end

  # The branch id can come from outside (console, services, later forms) —
  # never link a warehouse to another business's branch (IP-1).
  def branch_in_same_business
    return if branch.nil? || business_id.nil?

    errors.add(:branch, :other_business) if branch.business_id != business_id
  end

  def associated_branch_rules
    return if associated_branch_id.nil?

    errors.add(:associated_branch, :other_business) if associated_branch.nil? || associated_branch.business_id != business_id
    errors.add(:associated_branch, :transit) if transit?
    errors.add(:associated_branch, :owned_by_other_location) if kind_branch? && branch_id != associated_branch_id
  end

  def name_lock_needed?
    name.present? && business_id.present? && (new_record? || will_save_change_to_name?) &&
      self.class.connection.transaction_open?
  end

  def lock_name_for_uniqueness
    self.class.connection.execute(self.class.name_lock_statement(business_id, name))
  end

  def transit_name_reserved
    if transit?
      errors.add(:name, :reserved) unless name == TRANSIT_NAME
    elsif name.to_s.casecmp?(TRANSIT_NAME)
      errors.add(:name, :reserved)
    end
  end

  def transit_only_through_provisioning
    errors.add(:kind, :system_only) if transit? && !system_provisioning
  end

  def transit_never_changes
    return unless kind_in_database == TRANSIT_KIND

    errors.add(:base, :transit_warehouse_locked) if (changes_to_save.keys - %w[updated_at]).any?
  end

  def prevent_transit_destruction
    return unless kind_in_database == TRANSIT_KIND

    errors.add(:base, :transit_warehouse_locked)
    throw :abort
  end

  def structural_identity_unchanged
    errors.add(:business_id, :immutable) if will_save_change_to_business_id?
    return if kind_in_database.nil?

    errors.add(:kind, :immutable)      if will_save_change_to_kind?
    errors.add(:branch_id, :immutable) if will_save_change_to_branch_id?
  end
end
