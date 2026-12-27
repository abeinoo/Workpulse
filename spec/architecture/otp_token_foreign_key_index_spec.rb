require "rails_helper"

# Every foreign key of the OTP / API token tables has an index whose leading
# column is the foreign-key column (migration safety review 2026-12-11).
# PostgreSQL does not index the referencing side; without one, deleting or
# re-keying a referenced row scans the referencing table.
RSpec.describe "OTP and API token foreign keys are indexed" do
  tables = %w[messaging_deliveries verification_challenges business_registration_links registration_requests registration_request_profiles
              api_sessions api_access_tokens api_refresh_tokens]
  connection = ActiveRecord::Base.connection

  tables.each do |table|
    connection.foreign_keys(table).each do |fk|
      it "#{table}.#{fk.column} (→ #{fk.to_table}) has a supporting index" do
        leading = connection.indexes(table).map { |index| Array(index.columns).first.to_s }
        expect(leading).to include(fk.column.to_s)
      end
    end
  end
end
