# An administrator's invitation for an existing, pending employee account
# (owner-approved 2026-12-27; docs/architecture/account_invitations.md).
#
# Rows are written only by OrganizationAccess::Identity::AccountInvitations
# (issue / revoke) and ::InvitationActivation (open, contact verification,
# activation), and by User's save hooks (revocation on deactivation or a
# contact change). The token and the activation grant are never stored: only
# keyed digests. The state is derived from the columns (see the migration).
class AccountInvitation < ApplicationRecord
  LIFETIME = 7.days
  VERIFICATION_METHODS = %w[email_code google].freeze
  REVOKE_REASONS = %w[superseded revoked deactivated contact_changed].freeze

  belongs_to :business
  belongs_to :user
  belongs_to :created_by, class_name: "User"
  belongs_to :revoked_by, class_name: "User", optional: true

  validates :token_digest, :expires_at, presence: true
  validates :verification_method, inclusion: { in: VERIFICATION_METHODS }, allow_nil: true
  validates :revoke_reason, inclusion: { in: REVOKE_REASONS }, allow_nil: true

  # Not used and not revoked (it may still have expired).
  scope :unfinished, -> { where(used_at: nil, revoked_at: nil) }

  # Keyed HMAC (secret_key_base-derived, never stored) of a secret or a contact
  # value. The same key purpose is never reused for another kind of value.
  def self.digest(kind, value)
    raise ArgumentError, "unknown digest kind" unless %i[token grant contact challenge].include?(kind)
    return nil if value.blank?

    OpenSSL::HMAC.hexdigest("SHA256", key(kind), value.to_s)
  end

  def self.key(kind) = Rails.application.key_generator.generate_key("account-invitation/#{kind}-v1", 32)
  private_class_method :key

  # The digest of an account's exact stored contact.
  def self.contact_digest(user, kind) = digest(:contact, user.public_send(kind).to_s)

  def self.find_by_token(token)
    return nil if token.blank? || token.to_s.length > 200

    find_by(token_digest: digest(:token, token.to_s))
  end

  def used? = used_at.present?
  def revoked? = revoked_at.present?
  def expired?(now = Time.current) = expires_at <= now
  def usable?(now = Time.current) = !used? && !revoked? && !expired?(now)
  def contact_verified? = contact_verified_at.present?
  def opened? = opened_at.present?

  # True while the account still stores exactly the email and phone it stored
  # when this invitation was issued.
  def contact_snapshot_matches?(user)
    ActiveSupport::SecurityUtils.secure_compare(email_digest.to_s, self.class.contact_digest(user, "email").to_s) &&
      ActiveSupport::SecurityUtils.secure_compare(phone_digest.to_s, self.class.contact_digest(user, "phone_number").to_s)
  end

  # Called from User's after_save, inside the saving transaction: a
  # deactivation or a change of email / phone revokes every unfinished
  # invitation of the account. Returns the revoked ids (for the caller's audit).
  def self.revoke_unfinished_for!(user, reason:, actor: nil, now: Time.current)
    reason = reason.to_s
    raise ArgumentError, "unknown revoke reason" unless REVOKE_REASONS.include?(reason)

    ids = unfinished.where(user_id: user.id).lock.pluck(:id)
    return [] if ids.empty?

    where(id: ids).update_all(revoked_at: now, revoke_reason: reason, revoked_by_id: actor&.id,
                              grant_digest: nil, grant_expires_at: nil, updated_at: now)
    ids
  end
end
