# The global phone sign-in switch: one row (id 1), kept by the database
# (docs/architecture/phone_otp_sign_in.md §8.6.3). `enabled` is the default for
# businesses without an override; `generation` goes up at every disable, so
# nothing issued before it can work again.
#
# Triggers maintain generation and changed_at, revoke the phone sessions and
# write the append-only event. Change it only through
# OrganizationAccess::Identity::PhoneSignInGlobalSwitch.
class PhoneSignInSwitch < ApplicationRecord
  self.table_name = "phone_sign_in_switch"
  ROW_ID = 1

  attr_readonly :generation, :changed_at

  # Always read from the database, never memoized: another process may have just
  # switched phone sign-in off. nil when the row is missing, which refuses phone
  # sign-in for everybody.
  def self.current = uncached { find_by(id: ROW_ID) }
end
