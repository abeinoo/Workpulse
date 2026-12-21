# One API sign-in on one device — a token family (PR #223 §5; T-1…T-7).
# Revoking the session kills every access and refresh token issued through it.
# Written only through OrganizationAccess::ApiTokens services.
class ApiSession < ApplicationRecord
  PLATFORMS = %w[ios android web other].freeze
  # The last three belong to phone sign-in. Until its migration runs, the
  # database refuses them (api_sessions_revoked_reason_check); nothing writes them.
  REVOKE_REASONS = %w[logout logout_all admin_revoked refresh_reuse password_changed deactivated deleted
                      session_limit replaced_by_login
                      contact_changed business_deactivated feature_disabled].freeze

  belongs_to :business
  belongs_to :user
  belongs_to :revoked_by, class_name: "User", optional: true
  has_many :access_tokens,  class_name: "ApiAccessToken",  dependent: :delete_all
  has_many :refresh_tokens, class_name: "ApiRefreshToken", dependent: :delete_all

  validates :device_platform, inclusion: { in: PLATFORMS }
  validates :revoked_reason, inclusion: { in: REVOKE_REASONS }, allow_nil: true

  scope :unrevoked, -> { where(revoked_at: nil) }
  scope :live, ->(now = Time.current) { unrevoked.where("absolute_expires_at > ? AND idle_expires_at > ?", now, now) }

  def live?(now = Time.current) = revoked_at.nil? && absolute_expires_at > now && idle_expires_at > now

  # When the session stopped being usable (revocation or the first expiry).
  def ended_at = revoked_at || [ absolute_expires_at, idle_expires_at ].min
end
