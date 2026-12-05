require "rails_helper"

RSpec.describe OvernightShift do
  let(:work_date) { Date.new(2026, 12, 1) }

  describe ".departure_date" do
    {
      [ "09:00", "18:00" ] => Date.new(2026, 12, 1), # day shift
      [ "19:00", "03:00" ] => Date.new(2026, 12, 2), # overnight
      [ "22:00", "04:00" ] => Date.new(2026, 12, 2), # overnight
      [ "00:00", "23:59" ] => Date.new(2026, 12, 1), # whole calendar day
      [ "23:59", "00:00" ] => Date.new(2026, 12, 2), # one minute across midnight
      [ "09:00", "09:00" ] => Date.new(2026, 12, 2), # equal clock times: the next day (as Manual Attendance Entry)
      [ "9:05",  "17:00:00" ] => Date.new(2026, 12, 1) # unpadded / with seconds
    }.each do |(attendance, departure), expected|
      it "#{attendance} → #{departure} departs on #{expected}" do
        expect(described_class.departure_date(work_date, attendance, departure)).to eq(expected)
      end
    end

    it "crosses month and year boundaries" do
      expect(described_class.departure_date(Date.new(2026, 12, 31), "21:00", "05:00")).to eq(Date.new(2027, 1, 1))
      expect(described_class.departure_date(Date.new(2028, 2, 28), "21:00", "05:00")).to eq(Date.new(2028, 2, 29))
    end

    it "keeps the work date when either time is missing or unparseable" do
      expect(described_class.departure_date(work_date, nil, "03:00")).to eq(work_date)
      expect(described_class.departure_date(work_date, "19:00", "")).to eq(work_date)
      expect(described_class.departure_date(work_date, "19:00", "25:00")).to eq(work_date)
    end
  end

  describe ".minutes" do
    it "parses HH:MM clock times and rejects anything else" do
      expect(described_class.minutes("00:00")).to eq(0)
      expect(described_class.minutes("23:59")).to eq(1439)
      expect(described_class.minutes("7:30")).to eq(450)
      expect([ nil, "", "abc", "24:00", "12:60", "1230" ].map { described_class.minutes(_1) }).to all(be_nil)
    end
  end
end
