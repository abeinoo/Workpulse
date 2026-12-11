module Messaging
  # Circuit-breaker state of one channel (see Messaging::CircuitBreaker).
  class ChannelState < ApplicationRecord
    self.table_name = "messaging_channel_states"

    STATES  = %w[closed open].freeze
    REASONS = %w[daily_budget provider_failures manual].freeze

    validates :channel, inclusion: { in: Messaging::CHANNELS }, uniqueness: true
    validates :state, inclusion: { in: STATES }
    validates :reason, inclusion: { in: REASONS }, allow_nil: true

    def open? = state == "open"

    # The row for a channel, created on first use (race-safe).
    def self.for!(channel)
      find_by(channel: channel) || create!(channel: channel)
    rescue ActiveRecord::RecordNotUnique
      find_by!(channel: channel)
    end
  end
end
