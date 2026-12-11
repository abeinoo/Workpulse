# A 15-minute bearer token of an ApiSession (T-1). Only its keyed digest is stored.
class ApiAccessToken < ApplicationRecord
  belongs_to :api_session
  belongs_to :business
end
