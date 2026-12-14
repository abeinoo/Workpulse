module OrganizationAccess
  # The single write path for an employee's form fields — the web Employees
  # form (Admin::UsersController#create / #update) and POST / PATCH
  # /api/v1/employees.
  #
  # `attributes` must already be limited to UserPolicy#permitted_attributes (the
  # attribute tiers, OA-S1/S3/S5). This service then:
  #   1. assigns the profile and employment attributes;
  #   2. stages the account fields (status, login identifiers) through
  #      OrganizationAccess::Accounts.stage (decision D1, §14.2 #7);
  #   3. stages a requested role change through Accounts.stage_role, decided by
  #      OrganizationAccess::RoleAssignmentRule (OA-S2/S3) — a refused change
  #      saves nothing;
  #   4. saves.
  class SaveEmployee
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    def self.call(actor:, user:, attributes:)
      new(actor: actor, user: user, attributes: attributes).call
    end

    def initialize(actor:, user:, attributes:)
      @actor      = actor
      @user       = user
      @attributes = attributes.to_h.with_indifferent_access
    end

    def call
      attributes     = @attributes.dup
      account        = attributes.extract!(*Accounts::FIELDS)
      role_requested = attributes.key?(:permission_role_id)
      role_id        = attributes.delete(:permission_role_id)

      @user.assign_attributes(attributes)
      Accounts.stage(actor: @actor, user: @user, attributes: account)

      if role_requested && !Accounts.stage_role(actor: @actor, user: @user, role_id: role_id).allowed?
        @user.errors.add(:permission_role_id, I18n.t("admin.users.errors.cannot_assign_role"))
        return Result.new(ok: false, record: @user, error: :role_not_allowed)
      end

      return Result.new(ok: true, record: @user) if @user.save

      Result.new(ok: false, record: @user, error: :invalid)
    end
  end
end
