module Inventory
  # THE rule for a Stock Issue's cost attribution (decision 2026-12-02): which
  # branch benefits from an issue, kept separate from the warehouse it is
  # issued FROM. Every path that sets or changes an issue's warehouse or
  # beneficiary — Draft, Editor, Importer, Quick Issue — resolves through here,
  # and the approval / confirmation steps re-check it under the issue lock
  # (#recheck), so a crafted request or a direct service call is held to the
  # same rule as the form.
  #
  #   branch-owned source (kind "branch")
  #     → warehouse_owner: the warehouse's owning branch, always. Naming the
  #       same branch is accepted; another branch, or Unallocated, is refused.
  #   central / unclassified source
  #     → beneficiary: an ACTIVE branch of the actor's business (any type), or
  #     → unallocated: chosen explicitly, with a non-blank reason;
  #       both at once, a branch of another business, an inactive or unknown
  #       branch, or Unallocated without a reason is refused.
  #       Nothing chosen: refused when `require_choice` (submission, approval,
  #       Quick Issue, import); allowed only while an issue is a draft (it is
  #       then saved without an attribution and must get one before submission).
  #
  # No separate permission: whoever may issue from the warehouse (checked by
  # Inventory::IssueWarehouseReach, before this) may name any active branch of
  # the business. Naming a branch grants nothing — never that branch's
  # warehouse, data or reports; it is recorded on the issue (and copied to its
  # movements at posting) only as cost attribution.
  class IssueAttribution
    # Raised by callers that report refusals as exceptions (the importer).
    class Refused < StandardError; end

    Outcome = Struct.new(:ok, :branch_id, :cost_attribution, :unallocated_reason, :error, keyword_init: true) do
      def ok? = ok

      # The issue attributes to write.
      def attributes = { branch_id: branch_id, cost_attribution: cost_attribution, unallocated_reason: unallocated_reason }
    end

    # The attribution inputs a caller may accept from a request / form.
    PARAMS = %i[beneficiary_branch_id unallocated unallocated_reason].freeze

    def self.resolve(actor:, warehouse:, beneficiary_branch_id: nil, unallocated: false, unallocated_reason: nil,
                     require_choice: true)
      new(actor: actor, warehouse: warehouse).resolve(beneficiary_branch_id: beneficiary_branch_id, unallocated: unallocated,
                                                      unallocated_reason: unallocated_reason, require_choice: require_choice)
    end

    # The stored attribution of an issue, re-validated against the database as
    # it is now (the caller holds the issue's row lock). nil when it still
    # holds; otherwise the message. A legacy issue (no attribution) is left as
    # it was recorded — unless `require_choice` and its source is central.
    def self.recheck(issue, actor:, require_choice: false)
      warehouse = Warehouse.find_by(id: issue.warehouse_id, business_id: issue.business_id)
      return nil if issue.legacy_attribution? && !(require_choice && warehouse && !warehouse.kind_branch?)

      outcome = case issue.cost_attribution
      when "unallocated" then resolve(actor: actor, warehouse: warehouse, unallocated: true,
                                      unallocated_reason: issue.unallocated_reason, require_choice: require_choice)
      when nil then resolve(actor: actor, warehouse: warehouse, require_choice: require_choice)
      else resolve(actor: actor, warehouse: warehouse, beneficiary_branch_id: issue.branch_id, require_choice: require_choice)
      end
      return outcome.error unless outcome.ok?
      return I18n.t("inventory.stock_issues.attribution.errors.changed") if outcome.attributes != issue.slice(:branch_id, :cost_attribution, :unallocated_reason).symbolize_keys

      nil
    end

    def initialize(actor:, warehouse:)
      @actor     = actor
      @warehouse = warehouse
    end

    def resolve(beneficiary_branch_id:, unallocated:, unallocated_reason:, require_choice:)
      return failure(:warehouse_required) if @warehouse.nil? || @actor.nil? || @warehouse.business_id != @actor.business_id

      unallocated = ActiveModel::Type::Boolean.new.cast(unallocated) == true
      chosen      = beneficiary_branch_id.to_s.strip.presence
      reason      = unallocated_reason.to_s.strip.presence

      return owner(chosen, unallocated) if @warehouse.kind_branch?
      return failure(:both_chosen) if unallocated && chosen
      return unallocated_outcome(reason) if unallocated
      return beneficiary(chosen) if chosen
      return failure(:beneficiary_required) if require_choice

      Outcome.new(ok: true, branch_id: nil, cost_attribution: nil, unallocated_reason: nil)
    end

    private

    def owner(chosen, unallocated)
      return failure(:owner_not_unallocated) if unallocated
      return failure(:owner_fixed) if chosen && chosen != @warehouse.branch_id.to_s

      Outcome.new(ok: true, branch_id: @warehouse.branch_id, cost_attribution: "warehouse_owner", unallocated_reason: nil)
    end

    def unallocated_outcome(reason)
      return failure(:reason_required) if reason.nil?

      Outcome.new(ok: true, branch_id: nil, cost_attribution: "unallocated", unallocated_reason: reason)
    end

    def beneficiary(chosen)
      return failure(:beneficiary_invalid) unless chosen.match?(/\A\d+\z/)

      branch = Branch.where(business_id: @actor.business_id, active: true).find_by(id: chosen.to_i)
      return failure(:beneficiary_invalid) if branch.nil?

      Outcome.new(ok: true, branch_id: branch.id, cost_attribution: "beneficiary", unallocated_reason: nil)
    end

    def failure(code)
      Outcome.new(ok: false, error: I18n.t("inventory.stock_issues.attribution.errors.#{code}",
                                           warehouse: @warehouse&.name, branch: @warehouse&.owning_branch&.name))
    end
  end
end
