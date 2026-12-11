require "rails_helper"

RSpec.describe Messaging::RetentionJob do
  def delivery(at)
    travel_to(at) do
      Messaging::Delivery.create!(channel: "sms", category: "spec", template: "t", destination_digest: "d",
                                  provider: "fake", status: "sent")
    end
  end

  it "deletes delivery rows older than 12 months and keeps the rest" do
    old    = delivery(13.months.ago)
    recent = delivery(11.months.ago)
    described_class.perform_now
    expect(Messaging::Delivery.where(id: old.id)).to be_empty
    expect(Messaging::Delivery.where(id: recent.id)).to exist
  end
end
