# A single-use OpenID Connect nonce for Google Sign-In (10 minutes). Only a
# keyed digest is stored; a link nonce also carries a keyed digest of the user
# who requested it. Written and consumed only by
# OrganizationAccess::Identity::Google::Nonces.
class ExternalIdentityNonce < ApplicationRecord
  PURPOSES = %w[sign_in link].freeze

  validates :purpose, inclusion: { in: PURPOSES }
  validates :nonce_digest, :expires_at, presence: true
end
