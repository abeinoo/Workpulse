class BiometricDevice < ApplicationRecord
  belongs_to :business
  # The branch the device physically stands at: every punch it sends is logged
  # with this branch (BiometricPunchLog#branch_id, copied at receipt — moving
  # the device later never rewrites past logs). Optional while existing devices
  # are unassigned; never inferred from name or location_note.
  belongs_to :branch, optional: true
  has_many :biometric_punch_logs, dependent: :nullify

  before_validation :assign_new_token, on: :create

  validates :name,  presence: true, uniqueness: { scope: :business_id, case_sensitive: false }
  validates :token, presence: true, uniqueness: true
  validate  :branch_in_same_business
  validate  :branch_active, if: :will_save_change_to_branch_id?

  scope :active,        -> { where(active: true) }
  scope :for_business,  ->(business) { where(business: business) }
  scope :without_branch, -> { where(branch_id: nil) }

  # The plaintext token, readable only on the instance that just created or
  # regenerated it, so the issuing page can show it once. It is never read back
  # from the database for display.
  attr_reader :issued_token

  # Device tokens are 256-bit random values, so an unkeyed SHA-256 is enough
  # (no key to rotate: rotating one would lock out every installed device).
  # Hex of SHA-256 over the UTF-8 bytes — the same value the migration's SQL
  # backfill computes: encode(sha256(convert_to(token, 'UTF8')), 'hex').
  def self.digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  # The active device a presented token belongs to, or nil. Looked up by digest.
  # Compatible with every stage of the token-digest rollout:
  #   * before the token_digest column exists — by token, as before;
  #   * a row without a digest yet (written by older code) — by token, and its
  #     digest is filled in on the spot.
  def self.authenticate(token)
    return nil if token.blank?
    return active.find_by(token: token) unless digest_column?

    digest = digest(token)
    active.find_by(token_digest: digest) ||
      active.find_by(token_digest: nil, token: token)&.tap { |device| device.update_column(:token_digest, digest) }
  end

  def self.digest_column?
    column_names.include?("token_digest")
  end

  def self.generate_secure_token
    SecureRandom.urlsafe_base64(32)
  end

  # Issues a new token (the old one stops working at once); readable once
  # through #issued_token.
  def regenerate_token!
    assign_new_token
    save!
  end

  private

  def assign_new_token
    @issued_token = self.class.generate_secure_token
    self.token = @issued_token
    self.token_digest = self.class.digest(@issued_token) if self.class.digest_column?
  end

  def branch_in_same_business
    errors.add(:branch, :other_business) if branch && branch.business_id != business_id
  end

  # Only when the branch is (re)assigned: a device whose branch is deactivated
  # later can still be renamed, deactivated or moved to an active branch.
  def branch_active
    errors.add(:branch, :branch_inactive) if branch && !branch.active?
  end
end
