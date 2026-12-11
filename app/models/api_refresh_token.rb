# A single-use refresh token of an ApiSession (rotation chain, T-2). Only its
# keyed digest is stored; replay_payload (AR-encrypted) keeps the pair a refresh
# issued for the 10-second grace window and is then cleared.
class ApiRefreshToken < ApplicationRecord
  belongs_to :api_session
  belongs_to :business
  belongs_to :replaced_by, class_name: "ApiRefreshToken", optional: true

  encrypts :replay_payload
end
