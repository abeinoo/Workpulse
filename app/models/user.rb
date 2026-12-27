class User < ApplicationRecord
  include Attachable

  devise :database_authenticatable, :registerable, :recoverable, :rememberable

  # Phone sign-in generation: only database triggers change it (phone_otp_sign_in.md §8.6.4).
  attr_readonly :phone_session_generation

  has_one_attached :avatar
  has_one_attached :id_card
  has_one_attached :profile_photo
  has_one_attached :national_id_front
  has_one_attached :national_id_back

  validates_attachment :avatar,
    content_types: Attachable::IMAGE_CONTENT_TYPES,
    max_size:      Attachable::DEFAULT_MAX_SIZE

  validates_attachment :id_card,
    content_types: Attachable::DOCUMENT_CONTENT_TYPES,
    max_size:      Attachable::DEFAULT_DOCUMENT_SIZE

  validates_attachment :profile_photo,
    content_types: Attachable::IMAGE_CONTENT_TYPES,
    max_size:      Attachable::DEFAULT_MAX_SIZE

  validates_attachment :national_id_front,
    content_types: Attachable::DOCUMENT_CONTENT_TYPES,
    max_size:      Attachable::DEFAULT_DOCUMENT_SIZE

  validates_attachment :national_id_back,
    content_types: Attachable::DOCUMENT_CONTENT_TYPES,
    max_size:      Attachable::DEFAULT_DOCUMENT_SIZE

  belongs_to :business
  belongs_to :permission_role,  optional: true
  # Additive: first-class department link (backfilled from the legacy string
  # column, which is kept for backward compatibility). New features use this.
  belongs_to :department,       optional: true

  # Employee history is never deleted with the user (F-A5): any of these rows
  # refuses the deletion (restrict_with_error) — deactivate the employee instead.
  # See OrganizationAccess::DeleteUser.
  has_many :salary_profiles,       dependent: :restrict_with_error
  has_one  :active_salary_profile,
           -> { active.order(effective_from: :desc) },
           class_name: "SalaryProfile"
  has_many :attendance_records,    dependent: :restrict_with_error
  has_many :employee_requests,     dependent: :restrict_with_error
  has_many :advances,              dependent: :restrict_with_error
  has_many :payroll_entries,       dependent: :restrict_with_error
  has_many :employee_obligations,  dependent: :restrict_with_error, foreign_key: :user_id
  has_one  :employee_insurance_profile, dependent: :restrict_with_error

  # Performance evaluation (new module). employee_id is the subject of reviews
  # and observations; reviewer_id / observed_by_id are tracked separately.
  has_many :performance_reviews,      dependent: :restrict_with_error, foreign_key: :employee_id
  has_many :performance_observations, dependent: :restrict_with_error, foreign_key: :employee_id

  # Declared after the history checks above (dependent: callbacks run in
  # declaration order): attendance records reference shift assignments, so the
  # assignments are destroyed only once no history refused the deletion.
  has_many :shift_assignments,     dependent: :destroy

  # Custody (عهد) — any employee may hold one or more custody accounts. Restricted
  # on delete so a user with custody history can't be silently removed.
  has_many :custody_accounts, dependent: :restrict_with_error

  EMPLOYMENT_TYPES = %w[full_time part_time contract intern].freeze

  enum :employment_type, {
    full_time: "full_time",
    part_time: "part_time",
    contract:  "contract",
    intern:    "intern"
  }, prefix: :employment, validate: { allow_nil: true }

  scope :active,   -> { where(active: true) }
  scope :inactive, -> { where(active: false) }
  scope :by_department, ->(dept) { where(department: dept) }

  # Employees whose birthday (day + month, year ignored) falls on `date`. Pass
  # the business day (BusinessDay.current), never the calendar/browser day.
  # Feb 29 birthdays are celebrated on Feb 28 in non-leap years.
  scope :birthday_on, ->(date) {
    pairs = [ [ date.month, date.day ] ]
    pairs << [ 2, 29 ] if date.month == 2 && date.day == 28 && !date.leap?
    clause = Array.new(pairs.size, "(EXTRACT(MONTH FROM users.date_of_birth) = ? AND " \
                                   "EXTRACT(DAY FROM users.date_of_birth) = ?)").join(" OR ")
    where.not(date_of_birth: nil).where(clause, *pairs.flatten)
  }

  normalizes :email,               with: ->(e) { e.blank? ? nil : e.strip.downcase }
  normalizes :phone_number,        with: ->(phone) {
    digits = phone.to_s.gsub(/\D/, "")
    phone.to_s.start_with?("+") ? "+#{digits}" : digits
  }
  normalizes :identity_card_number,     with: ->(v) { v.strip.upcase }
  normalizes :employee_code,            with: ->(v) { v.blank? ? nil : v.strip }
  normalizes :emergency_contact_phone,  with: ->(phone) {
    next nil if phone.blank?
    digits = phone.to_s.gsub(/\D/, "")
    phone.to_s.start_with?("+") ? "+#{digits}" : digits
  }

  attr_accessor :login

  validates :preferred_locale, inclusion: { in: %w[en ar] }, allow_blank: true
  validates :employee_code,            uniqueness: { scope: :business_id, case_sensitive: false },
                                       allow_blank: true
  validates :phone_number,             uniqueness: true, allow_blank: true
  validates :emergency_contact_phone,  length: { minimum: 5, maximum: 20 }, allow_blank: true
  validates :identity_card_number, uniqueness: { case_sensitive: false },
                                   length: { minimum: 5, maximum: 30 },
                                   allow_blank: true
  validates :email, uniqueness: { case_sensitive: false }, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validates :first_name, :last_name, presence: true
  validates :address, length: { maximum: 500 }
  validates :business, presence: true
  validates :password, length: { minimum: 6, maximum: 128 }, if: :password_required?
  validates_confirmation_of :password, if: :password_required?
  validate :phone_or_email_present
  validate :date_of_birth_not_in_future
  validate :job_title_from_catalog, if: :will_save_change_to_job_title?
  # A role from another business must never be assigned (OA-S2).
  validate :permission_role_in_same_business, if: :will_save_change_to_permission_role_id?
  # Nor another business's department (BUG-042).
  validate :department_in_same_business, if: :will_save_change_to_department_id?


  # Auto-assign a numeric employee_code on creation when none was provided.
  # Runs inside the INSERT transaction (before_create) so the advisory lock it
  # takes is held until COMMIT — see #assign_employee_code.
  before_create :assign_employee_code, if: :generate_employee_code?

  # Contact trust (OTP TQ-1, D2, D12; docs/architecture/otp_verification_architecture.md §6).
  # Each login contact carries legacy | unverified | verified. Changing a
  # contact always makes it unverified (or NULL when removed) — only the
  # Organization & Access identity workflows mark a contact verified, after a
  # successful one-time code on that exact value (Identity::ContactTrust).
  CONTACT_KINDS = %w[phone_number email].freeze
  CONTACT_STATES = %w[legacy unverified verified].freeze
  RECOVERABLE_CONTACT_STATES = %w[legacy verified].freeze

  before_save :reset_changed_contact_trust

  # D16: deactivation or a contact change invalidates every outstanding
  # one-time-code challenge of the account, in the saving transaction (grants
  # are bound to these columns and invalidate themselves).
  after_save :invalidate_verification_challenges, unless: :previously_new_record?

  # API token sessions (PR #223 §8): a password change (any path — the hash
  # changes) or a deactivation revokes every API session of the account in the
  # saving transaction. Tokens would fail anyway (credential fingerprint /
  # active_for_authentication?); this keeps "my devices" and admin views true.
  # Callers may name the acting administrator for the audit entry.
  attr_accessor :api_revocation_actor
  after_save :revoke_api_sessions_on_account_change, unless: :previously_new_record?

  # Account invitations: a deactivation or a change of the stored email or
  # phone revokes every unfinished invitation in the saving transaction (an
  # invitation is bound to the contacts stored when it was issued; the check
  # at every use refuses anyway, this keeps the record and the admin view true).
  # No `dependent:`: an invitation is security history, so its foreign key
  # refuses deleting the user (DeleteUser answers :linked_records) — it is not
  # one of the F-A5 employee-history associations.
  has_many :account_invitations
  after_save :revoke_account_invitations_on_account_change, unless: :previously_new_record?

  # Arbitrary, app-wide namespace key for the employee_code advisory lock, so it
  # never clashes with locks taken elsewhere. Paired with business_id below.
  EMPLOYEE_CODE_LOCK_NAMESPACE = 0x4543

  def self.find_for_database_authentication(warden_conditions)
    login = warden_conditions[:login].to_s.strip
    if login.include?("@")
      find_by("LOWER(email) = ?", login.downcase)
    else
      find_by_phone_login(login)
    end
  end

  # Sign-in lookup by a typed phone number in any format PhoneNumber treats as
  # equivalent (e.g. Egyptian 01… / +20… / 20… / 00 20…, Arabic-Indic digits).
  # An exact match on the stored value wins; otherwise the number must
  # identify exactly one account, so an ambiguous login never picks one.
  def self.find_by_phone_login(login)
    candidates = where(phone_number: PhoneNumber.stored_forms(login)).to_a
                   .select { |user| PhoneNumber.equivalent?(user.phone_number, login) }
    exact = candidates.find { |user| user.phone_number == normalize_value_for(:phone_number, login) }
    exact || (candidates.one? ? candidates.first : nil)
  end

  def active_for_authentication?
    super && active?
  end

  def inactive_message
    active? ? super : :inactive
  end

  # True when `date` (the business day) is this employee's birthday. Mirrors
  # the .birthday_on scope, including the Feb 29 → Feb 28 fallback.
  def birthday_on?(date)
    return false if date_of_birth.nil?
    return true if date_of_birth.month == date.month && date_of_birth.day == date.day

    date_of_birth.month == 2 && date_of_birth.day == 29 &&
      date.month == 2 && date.day == 28 && !date.leap?
  end

  def full_name
    "#{first_name} #{last_name}".strip
  end

  # The trust state of a login contact: nil when the contact is blank;
  # "unverified" for a value without a recorded state (written outside the model).
  def contact_status(kind)
    kind = kind.to_s
    raise ArgumentError, "unknown contact kind" unless CONTACT_KINDS.include?(kind)
    return nil if public_send(kind).blank?

    public_send("#{kind}_status").presence || "unverified"
  end

  def contact_verified?(kind) = contact_status(kind) == "verified"

  # D2: only a legacy (pre-OTP) or verified contact may recover an account.
  def contact_recoverable?(kind) = RECOVERABLE_CONTACT_STATES.include?(contact_status(kind))

  # Pending activation: an account an administrator created (or a join
  # request approval created) that its holder has not activated yet. Two ways
  # out: an account invitation completed after the holder proved a stored
  # contact (activated_at; OrganizationAccess::Identity::InvitationActivation),
  # or a password set earlier (legacy registration, administrator reset).
  def pending_activation? = activated_at.nil? && encrypted_password.blank?

  # For OrganizationAccess::Identity only: stage a contact value that a
  # one-time code has just proved (contact change), so this save stores it as
  # verified instead of unverified.
  def assign_verified_contact(kind, value, at: Time.current)
    kind = kind.to_s
    raise ArgumentError, "unknown contact kind" unless CONTACT_KINDS.include?(kind)

    @verified_contact_write = kind
    self[kind] = value
    self["#{kind}_status"] = "verified"
    self["#{kind}_verified_at"] = at
  end

  # One-time grants (OTP §5.8): purpose-bound, 10 minutes, and bound to the
  # password hash, account status and contacts — so completing the grant (which
  # sets a password), a password change, deactivation or a contact change makes
  # every outstanding grant invalid at once (single use, D16). (The one-time-code
  # activation grant was retired with that flow on 2026-12-27: accounts are
  # activated through AccountInvitation.)
  generates_token_for :password_recovery, expires_in: 10.minutes do
    [ encrypted_password.to_s, active, phone_number.to_s, email.to_s ]
  end

  PROFILE_COMPLETION_FIELDS = [
    :phone_number, :email, :job_title, :department,
    :hire_date, :employment_type,
    :emergency_contact_name, :emergency_contact_phone,
    :identity_card_number
  ].freeze

  def profile_completion_percentage
    filled = PROFILE_COMPLETION_FIELDS.count { |f| send(f).present? }
    photo_filled = profile_photo.attached? ? 1 : 0
    total = PROFILE_COMPLETION_FIELDS.size + 1
    ((filled + photo_filled) * 100.0 / total).round
  end

  def profile_completion_grade
    pct = profile_completion_percentage
    if pct >= 90 then :complete
    elsif pct >= 60 then :partial
    else :incomplete
    end
  end

  def owner?
    business.owner_id == id
  end

  # Branch access through `permissions` (most-specific first) — the resolved
  # grant of OrganizationAccess::BranchAccess, the single branch-access rule
  # (2026-12-06). There is no management assignment on branches any more.
  def branch_access(*permissions)
    OrganizationAccess::BranchAccess.for(self, *permissions)
  end

  # Whether `permissions` reach every branch of the business (owner / All
  # Branches) — the same answer as branch_access(...).all?, without resolving
  # any branch list.
  def all_branches_access?(*permissions)
    OrganizationAccess::BranchAccess.all_branches?(self, *permissions)
  end

  # Single source of truth for "which ShiftAssignment applies to this user on
  # this date" — see Shifts::AssignmentResolver for why this can't simply be
  # `shift_assignments.current.first` once a user may hold a concurrent
  # temporary_coverage assignment alongside their regular one.
  def effective_shift_assignment_on(date = Date.current, time: nil)
    Shifts::AssignmentResolver.for(user: self, date: date, time: time)
  end

  # The branch this user is effectively working at on `date` — a
  # temporary_coverage assignment (if active) wins over the regular one,
  # never mutating either. nil when the user has no active assignment at all
  # (branchless/non-attendance-enabled employees).
  def effective_branch_on(date = Date.current, time: nil)
    effective_shift_assignment_on(date, time: time)&.branch
  end

  # Returns true when this user should see the management sidebar layout.
  # Owners always get the management sidebar. All other users are routed by
  # the workspace field on their PermissionRole — "management" → grouped
  # management sidebar; "employee" → flat personal sidebar. Adding new
  # permissions never requires touching this method.
  def management_sidebar?
    return true if owner?

    permission_role&.management_workspace? || false
  end

  def can?(permission)
    return true if owner?
    return false unless permission_role

    permission_role.has_permission?(permission)
  end

  # Who may hold a Daily Reconciliation's deposit responsibility — the same
  # rule the Day Close depositor picker and TillHandoverCreator apply: an
  # active employee who can record deposits (TillDepositPolicy#create?).
  def eligible_depositor? = active? && can?(:create_till_deposit)

  # Inventory warehouse access — the ONE rule (approved 2026-11-27): the
  # explicit warehouse scope configured on the user's role for each inventory
  # permission (PermissionRole::WAREHOUSE_SCOPE_OPTIONS). Pass the
  # permission(s) the check is about: the ones that each authorize that same
  # action on their own (e.g. approve_goods_receipts or its umbrella
  # manage_inventory — Inventory::WarehousePermissions). For each of them the
  # user HOLDS, its own scope contributes its own warehouses:
  #   branch_warehouse     today's shift-branch warehouse (or none)
  #   selected_warehouses  exactly that permission's list (or none)
  #   no scope             nothing — a missing scope never grants access
  # A scope is never shared with, inherited from or widened by another
  # permission. Returns a sorted Array (possibly empty = no warehouse);
  # nil — every operational warehouse of their own business — only for the
  # business owner, the single unrestricted case. Naming no permission is a
  # programming error.
  def inventory_warehouse_ids(*permissions)
    requested = permissions.flatten.compact.map(&:to_s).uniq
    raise ArgumentError, "name the inventory permission(s) this warehouse check is about" if requested.empty?
    return nil if owner?

    role = permission_role
    return [] if role.nil? || business_id.nil?

    requested.each_with_object([]) do |permission, union|
      next unless can?(permission)

      scope = role.warehouse_scope_for(permission)
      union.concat(scoped_inventory_warehouse_ids(permission, scope)) if scope
    end.uniq.sort
  end

  # The branch scope configured for a permission on the user's role, or nil.
  # nil (or an invalid value) grants no branch — there is no hierarchy
  # fallback any more. Owners always resolve to all_branches. Prefer
  # #branch_access, which also resolves the branches.
  def scope_for(permission)
    return PermissionRole::ALL_BRANCHES if owner?

    permission_role&.scope_for(permission)
  end

  private

  # One configured scope's answer: always an Array — anything else raises
  # rather than ever resolving to "every warehouse".
  def scoped_inventory_warehouse_ids(permission, scope)
    ids = OrganizationAccess::WarehouseAccessProvider.scoped_warehouse_ids_for(self, permission: permission, scope: scope)
    return ids if ids.is_a?(Array)

    raise ArgumentError, "WarehouseAccessProvider returned #{ids.inspect} for the #{scope} scope of #{permission}"
  end

  def revoke_api_sessions_on_account_change
    reason = :deactivated if saved_change_to_active? && !active?
    reason ||= :password_changed if saved_change_to_encrypted_password?
    return unless reason

    OrganizationAccess::ApiTokens::Revoker.revoke_all!(user_id: id, reason: reason, actor: api_revocation_actor || self)
  end

  def revoke_account_invitations_on_account_change
    reason = :deactivated if saved_change_to_active? && !active?
    reason ||= :contact_changed if CONTACT_KINDS.any? { |kind| saved_change_to_attribute?(kind) }
    return unless reason

    actor = api_revocation_actor
    revoked = AccountInvitation.revoke_unfinished_for!(self, reason: reason, actor: actor)
    return if revoked.empty?

    # Fail-closed: the revocation commits only together with its audit entry.
    OrganizationAccess::Identity::AccountInvitations.audit_revocation!(user: self, invitation_ids: revoked,
                                                                       reason: reason, actor: actor || self)
  end

  def reset_changed_contact_trust
    CONTACT_KINDS.each do |kind|
      next unless will_save_change_to_attribute?(kind)
      next if @verified_contact_write == kind

      self["#{kind}_status"]      = public_send(kind).blank? ? nil : "unverified"
      self["#{kind}_verified_at"] = nil
    end
    @verified_contact_write = nil
  end

  def invalidate_verification_challenges
    if saved_change_to_active? && !active?
      Verification.cancel_for_subject!(self, reason: :deactivated)
    elsif CONTACT_KINDS.any? { |kind| saved_change_to_attribute?(kind) }
      Verification.cancel_for_subject!(self, reason: :contact_changed)
    end
  end

  def generate_employee_code?
    employee_code.blank? && business_id.present?
  end

  # Race-safe employee_code generation.
  #
  # A transaction-level Postgres advisory lock (pg_advisory_xact_lock), keyed by
  # business, serializes concurrent creations within the same business: a second
  # creation blocks here until the first COMMITs, then reads the now-updated
  # maximum — so two employees created at the same time can never receive the
  # same code. The lock auto-releases at COMMIT/ROLLBACK. The per-business unique
  # index on lower(employee_code) is the final database-level backstop.
  def assign_employee_code
    self.class.connection.execute(
      "SELECT pg_advisory_xact_lock(#{EMPLOYEE_CODE_LOCK_NAMESPACE}, #{business_id.to_i})"
    )
    self.employee_code = business.next_employee_code.to_s
  end

  # A newly set / changed job title must come from the business's managed list
  # (JobTitle). Unchanged legacy values are left alone.
  def job_title_from_catalog
    return if job_title.blank? || business_id.blank?

    errors.add(:job_title, :not_in_list) unless JobTitle.selectable?(business_id, job_title)
  end

  def permission_role_in_same_business
    return if permission_role.nil? || permission_role.business_id == business_id

    errors.add(:permission_role, :invalid)
  end

  def department_in_same_business
    return if department.nil? || department.business_id == business_id

    errors.add(:department_id, :other_business)
  end

  def date_of_birth_not_in_future
    return if date_of_birth.blank?

    today = business ? BusinessDay.current(context: business) : Date.current
    errors.add(:date_of_birth, :in_future) if date_of_birth > today
  end

  def phone_or_email_present
    errors.add(:base, "Phone number or email must be present") if phone_number.blank? && email.blank?
  end

  def password_required?
    password.present? || password_confirmation.present?
  end
end
