# A business's self-registration link / QR (OTP D3): rotatable, revocable, one
# active per business. The token is a bearer capability that only allows
# submitting a request for administrator review. Looked up by SHA-256 digest;
# the token itself is kept Active-Record-encrypted so authorized admins can
# display the link again. Write through OrganizationAccess::Identity::RegistrationLinks.
class BusinessRegistrationLink < ApplicationRecord
  belongs_to :business
  belongs_to :branch, optional: true
  belongs_to :created_by, class_name: "User"
  belongs_to :revoked_by, class_name: "User", optional: true
  has_many   :registration_requests, foreign_key: :registration_link_id, inverse_of: :registration_link,
                                     dependent: :restrict_with_error

  encrypts :token

  scope :active, -> { where(revoked_at: nil) }

  def active? = revoked_at.nil?

  def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

  def self.resolve(token)
    return nil if token.blank? || token.to_s.length > 200

    active.find_by(token_digest: digest(token))
  end
end
