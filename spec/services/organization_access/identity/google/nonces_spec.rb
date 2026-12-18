require "rails_helper"

# Single-use OIDC nonces (docs/architecture/google_sign_in.md §6).
RSpec.describe OrganizationAccess::Identity::Google::Nonces do
  let(:business) { create(:business) }
  let(:user) { create(:user, business: business) }
  let(:other) { create(:user, business: business) }

  it "stores only a keyed digest and expires after 10 minutes" do
    issued = described_class.issue!(purpose: "sign_in")
    row = ExternalIdentityNonce.last
    expect(row.nonce_digest).not_to include(issued.nonce)
    expect(row.nonce_digest).to match(/\A\h{64}\z/)
    expect(row.user_binding).to be_nil
    expect(issued.expires_at).to be_within(2.seconds).of(10.minutes.from_now)
  end

  it "is consumed exactly once" do
    nonce = described_class.issue!(purpose: "sign_in").nonce
    expect(described_class.usable?(nonce: nonce, purpose: "sign_in")).to be(true)
    expect(described_class.consume!(nonce: nonce, purpose: "sign_in")).to be(true)
    expect(described_class.consume!(nonce: nonce, purpose: "sign_in")).to be(false)
    expect(described_class.usable?(nonce: nonce, purpose: "sign_in")).to be(false)
  end

  it "is refused after it expires" do
    nonce = described_class.issue!(purpose: "sign_in").nonce
    travel 11.minutes do
      expect(described_class.consume!(nonce: nonce, purpose: "sign_in")).to be(false)
    end
  end

  it "is bound to its purpose and, for link, to its user" do
    sign_in_nonce = described_class.issue!(purpose: "sign_in").nonce
    link_nonce = described_class.issue!(purpose: "link", user: user).nonce
    expect(described_class.usable?(nonce: sign_in_nonce, purpose: "link", user: user)).to be(false)
    expect(described_class.usable?(nonce: link_nonce, purpose: "sign_in")).to be(false)
    expect(described_class.usable?(nonce: link_nonce, purpose: "link", user: other)).to be(false)
    expect(described_class.consume!(nonce: link_nonce, purpose: "link", user: user)).to be(true)
  end

  it "refuses unknown, blank and oversized nonces" do
    expect(described_class.usable?(nonce: "never-issued", purpose: "sign_in")).to be(false)
    expect(described_class.usable?(nonce: "", purpose: "sign_in")).to be(false)
    expect(described_class.usable?(nonce: "x" * 200, purpose: "sign_in")).to be(false)
  end

  it "requires a user for link and none for sign-in" do
    expect { described_class.issue!(purpose: "link") }.to raise_error(ArgumentError)
    expect { described_class.issue!(purpose: "sign_in", user: user) }.to raise_error(ArgumentError)
    expect { described_class.issue!(purpose: "other") }.to raise_error(ArgumentError)
  end

  it "enforces the link binding in the database" do
    expect do
      ExternalIdentityNonce.create!(nonce_digest: "a" * 64, purpose: "link", user_binding: nil,
                                    expires_at: 1.minute.from_now, created_at: Time.current)
    end.to raise_error(ActiveRecord::StatementInvalid, /external_identity_nonces_link_binding/)
  end

  it "purges long-expired rows when issuing" do
    described_class.issue!(purpose: "sign_in")
    travel 2.hours do
      described_class.issue!(purpose: "sign_in")
      expect(ExternalIdentityNonce.count).to eq(1)
    end
  end
end
