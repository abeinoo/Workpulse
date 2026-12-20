require "rails_helper"

# BUG-085 (docs/quality/deferred-bugs.md): the circuit-breaker row of a channel
# is created on first use. With no row yet, simultaneous first uses on separate
# database connections (real commits) must all get the one row — never an
# aborted transaction, a uniqueness error or a second row.
RSpec.describe "Messaging channel state creation under concurrency (two connections)" do
  include_context "otp two connections"

  before do
    expect(Messaging::ChannelState.count).to eq(0) # the table starts empty (guard of the harness)
  end

  it "lets every simultaneous first CircuitBreaker.allow? succeed with one row" do
    allow_check = -> { Messaging::CircuitBreaker.allow?("email") }

    results = race(allow_check, allow_check, allow_check, allow_check)
    expect(results).to all(be(true))
    expect(Messaging::ChannelState.where(channel: "email").count).to eq(1)
  end

  it "never aborts the caller's transaction when the row is created concurrently" do
    inside_transaction = lambda do
      ActiveRecord::Base.transaction do
        state = Messaging::ChannelState.for!("sms")
        Messaging::ChannelState.lock.find_by!(channel: "sms") # the transaction is still usable
        state.channel
      end
    end

    expect(race(inside_transaction, inside_transaction, inside_transaction)).to all(eq("sms"))
    expect(Messaging::ChannelState.where(channel: "sms").sole).to have_attributes(state: "closed", consecutive_failures: 0)
  end
end
