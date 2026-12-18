# An external (OpenID Connect) identity linked to one WorkPulse user — today
# only Google (docs/architecture/google_sign_in.md; G-1…G-6).
#
# Google is an identity provider only: a live link lets its owner sign in with
# a verified Google ID token, and WorkPulse still issues its own session or API
# tokens. Identified by (provider, subject) — Google's stable `sub`; the email
# is display-only and never used to find an account.
#
# Written only by OrganizationAccess::Identity::Google::{Link,Unlink,SignIn}.
# Unlinking is soft (unlinked_at / unlinked_by_id) so the row stays part of the
# audit trail. The row's business is always its user's business (composite
# foreign key onto users (id, business_id), plus the validation below).
class ExternalIdentity < ApplicationRecord
  PROVIDERS = %w[google].freeze

  belongs_to :business
  belongs_to :user
  belongs_to :unlinked_by, class_name: "User", optional: true

  validates :provider, inclusion: { in: PROVIDERS }
  validates :subject, presence: true, length: { maximum: 255 }
  validates :linked_at, presence: true
  validate :user_in_same_business

  scope :live, -> { where(unlinked_at: nil) }

  def live? = unlinked_at.nil?

  private

  def user_in_same_business
    return if user.nil? || business_id.nil?

    errors.add(:user, :invalid) unless user.business_id == business_id
  end
end
