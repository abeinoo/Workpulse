require "rails_helper"

# Business#settings is ONE serialized column. These pin that a save from a
# stale copy writes only the keys that copy changed, onto the stored hash —
# never putting back other keys. (The protected Stock Issue workflow keys are
# pinned by their own service specs.)
RSpec.describe Business, "settings — stale copies" do
  let!(:business) { create(:business) }

  def stored = Business.find(business.id).settings.to_h

  it "keeps another copy's concurrent change to a different key" do
    first  = Business.find(business.id)
    second = Business.find(business.id)

    first.update!(finance_overdue_days: 7)
    second.update!(attendance_suspicious_duration_hours: 10)

    expect(stored).to include("finance_overdue_days" => 7, "attendance_suspicious_duration_hours" => 10)
  end

  it "the later of two copies wins for the same key (last write, no merge of values)" do
    first  = Business.find(business.id)
    second = Business.find(business.id)

    first.update!(finance_overdue_days: 7)
    second.update!(finance_overdue_days: 9)

    expect(stored["finance_overdue_days"]).to eq(9)
  end

  it "a save that does not change settings does not write the column at all" do
    stale = Business.find(business.id)
    Business.find(business.id).update!(finance_overdue_days: 7)

    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      statements << payload[:sql] if payload[:sql].match?(/\AUPDATE "businesses"/)
    end
    stale.update!(name: "Renamed")
    ActiveSupport::Notifications.unsubscribe(subscriber)

    expect(statements.size).to eq(1)
    expect(statements.first).not_to include('"settings"')
    expect(stored["finance_overdue_days"]).to eq(7)
  end
end
