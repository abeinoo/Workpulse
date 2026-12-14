require "rails_helper"
require Rails.root.join("db/migrate/20261214100000_add_token_digest_to_biometric_devices")

# Runs the migration's real `up` / `down` inside the example's transaction
# (PostgreSQL DDL is transactional, so the test schema is restored afterwards;
# inside a transaction the index is built plainly instead of CONCURRENTLY).
# Checks: the SQL backfill computes exactly BiometricDevice.digest, existing
# devices authenticate after it, a re-run changes nothing, `down` loses no data.
RSpec.describe "AddTokenDigestToBiometricDevices migration (up / down / retry)" do
  let(:conn)      { ActiveRecord::Base.connection }
  let(:migration) { AddTokenDigestToBiometricDevices.new.tap { |m| m.verbose = false } }
  let(:index)     { AddTokenDigestToBiometricDevices::INDEX_NAME }

  after { BiometricDevice.reset_column_information }

  def run(direction)
    migration.migrate(direction)
    BiometricDevice.reset_column_information
  end

  def digest_of(device) = conn.select_value("SELECT token_digest FROM biometric_devices WHERE id = #{device.id}")

  it "computes in SQL exactly the digest the application looks up" do
    [ "abc", "device-token-1", SecureRandom.urlsafe_base64(32), "ünïcødé-tøken" ].each do |token|
      sql = conn.select_value("SELECT encode(sha256(convert_to(#{conn.quote(token)}, 'UTF8')), 'hex')")
      expect(sql).to eq(BiometricDevice.digest(token))
    end
  end

  it "adds the column and unique index from the pre-migration schema and backfills every device" do
    devices = create_list(:biometric_device, 3)
    tokens  = devices.map(&:issued_token)

    run(:down)
    expect(conn.column_exists?(:biometric_devices, :token_digest)).to be(false)
    expect(conn.index_name_exists?(:biometric_devices, index)).to be(false)
    expect(BiometricDevice.find(devices.first.id).token).to eq(tokens.first) # down keeps the plaintext column

    # Old code (no digest column) still authenticates.
    expect(BiometricDevice.authenticate(tokens.first)).to eq(devices.first)

    run(:up)
    expect(conn.column_exists?(:biometric_devices, :token_digest)).to be(true)
    expect(conn.indexes(:biometric_devices).find { |i| i.name == index }).to have_attributes(unique: true,
                                                                                               columns: [ "token_digest" ])
    devices.zip(tokens).each do |device, token|
      expect(digest_of(device)).to eq(BiometricDevice.digest(token))
      expect(BiometricDevice.authenticate(token)).to eq(device)
    end
  end

  it "can be re-run over an applied schema without changing anything" do
    device = create(:biometric_device)
    before = digest_of(device)

    run(:up)
    expect(digest_of(device)).to eq(before)
    expect(conn.indexes(:biometric_devices).count { |i| i.name == index }).to eq(1)
  end

  it "only fills missing digests" do
    filled  = create(:biometric_device)
    missing = create(:biometric_device).tap { |d| d.update_column(:token_digest, nil) }
    token   = missing.issued_token

    run(:up)
    expect(digest_of(missing)).to eq(BiometricDevice.digest(token))
    expect(digest_of(filled)).to eq(BiometricDevice.digest(filled.issued_token))
  end
end
