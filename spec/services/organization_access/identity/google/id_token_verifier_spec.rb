require "rails_helper"

# Google ID token verification (docs/architecture/google_sign_in.md §5): every
# check is the `jwt` library's; these examples pin which tokens are refused.
RSpec.describe OrganizationAccess::Identity::Google::IdTokenVerifier do
  include_context "google sign-in"

  let(:nonce) { "nonce-#{SecureRandom.hex(8)}" }
  let(:verifier) { described_class.new }

  def verify(token, expected_nonce = nonce) = verifier.call(id_token: token, nonce: expected_nonce)

  it "accepts a valid token and returns sub, email and email_verified" do
    result = verify(google_id_token(nonce: nonce, sub: "1029384756", email: "Person@Example.com"))
    expect(result).to be_ok
    expect(result.record).to have_attributes(subject: "1029384756", email: "person@example.com", email_verified: true)
  end

  it "accepts the bare issuer accounts.google.com and the other configured client id" do
    expect(verify(google_id_token(nonce: nonce, iss: "accounts.google.com"))).to be_ok
    expect(verify(google_id_token(nonce: nonce, aud: "test-ios-client.apps.googleusercontent.com",
                                  azp: "test-ios-client.apps.googleusercontent.com"))).to be_ok
  end

  it "accepts an Android-style token: web client in aud, its own client in azp" do
    expect(verify(google_id_token(nonce: nonce, azp: "android-client.apps.googleusercontent.com"))).to be_ok
  end

  it "reports an unverified email without refusing the token" do
    expect(verify(google_id_token(nonce: nonce, email_verified: false)).record.email_verified).to be(false)
  end

  {
    "an expired token"                => -> { { exp: 2.minutes.ago.to_i, iat: 2.hours.ago.to_i } },
    "a token issued in the future"    => -> { { iat: 10.minutes.from_now.to_i } },
    "a token not yet valid (nbf)"     => -> { { nbf: 10.minutes.from_now.to_i } },
    "another audience"                => -> { { aud: "someone-else.apps.googleusercontent.com" } },
    "another issuer"                  => -> { { iss: "https://evil.example.com" } },
    "a missing sub"                   => -> { { sub: nil } },
    "a blank sub"                     => -> { { sub: " " } },
    "several audiences without a configured azp" =>
      -> { { aud: [ GoogleSignInHelpers::WEB_CLIENT, "other" ], azp: "other" } }
  }.each do |label, claims|
    it "refuses #{label}" do
      expect(verify(google_id_token(nonce: nonce, **instance_exec(&claims))).error).to eq(:invalid)
    end
  end

  it "refuses a missing nonce claim, a different nonce and an empty expected nonce" do
    expect(verify(google_id_token(nonce: nil)).error).to eq(:invalid)
    expect(verify(google_id_token(nonce: "other-nonce")).error).to eq(:invalid)
    expect(verify(google_id_token(nonce: nonce), "").error).to eq(:invalid)
  end

  it "refuses a token signed by another key under the known kid (forged)" do
    expect(verify(google_id_token(nonce: nonce, key: GoogleSignInHelpers.other_key)).error).to eq(:invalid)
  end

  it "refuses alg none and HS256 signed with the public key (algorithm confusion)" do
    unsigned = JWT.encode(google_claims(nonce: nonce), nil, "none", { kid: GoogleSignInHelpers::KID })
    expect(verify(unsigned).error).to eq(:invalid)
    # Built by hand: the jwt gem refuses to sign HS256 with a public key.
    segments = [ { alg: "HS256", typ: "JWT", kid: GoogleSignInHelpers::KID }, google_claims(nonce: nonce) ]
               .map { |part| Base64.urlsafe_encode64(part.to_json, padding: false) }
    mac = OpenSSL::HMAC.digest("SHA256", GoogleSignInHelpers.signing_key.public_key.to_pem, segments.join("."))
    hmac = [ *segments, Base64.urlsafe_encode64(mac, padding: false) ].join(".")
    expect(verify(hmac).error).to eq(:invalid)
  end

  it "refuses an access token, garbage and an oversized token" do
    expect(verify("ya29.a0AfH6SMBopaqueAccessToken").error).to eq(:invalid)
    expect(verify("").error).to eq(:invalid)
    expect(verify("x" * 5000).error).to eq(:invalid)
  end

  it "refuses a token whose kid stays unknown after a refetch" do
    expect(verify(google_id_token(nonce: nonce, kid: "rotated-away")).error).to eq(:invalid)
  end

  context "when Google's keys cannot be fetched" do
    around do |example|
      original = OrganizationAccess::Identity::Google::KeySet.shared
      OrganizationAccess::Identity::Google::KeySet.shared =
        OrganizationAccess::Identity::Google::KeySet.new(fetcher: -> { raise OrganizationAccess::Identity::Google::KeySet::FetchFailed, "down" })
      example.run
    ensure
      OrganizationAccess::Identity::Google::KeySet.shared = original
    end

    it "answers unavailable, never valid" do
      expect(described_class.new.call(id_token: google_id_token(nonce: nonce), nonce: nonce).error).to eq(:unavailable)
    end
  end

  it "accepts a token signed with a NEW key only after Google publishes it" do
    new_key = OpenSSL::PKey::RSA.generate(2048)
    token = google_id_token(nonce: nonce, key: new_key, kid: "new-kid")
    expect(verify(token).error).to eq(:invalid)
    rotated = { keys: JSON.parse(GoogleSignInHelpers.jwks_body)["keys"] +
                      JSON.parse(GoogleSignInHelpers.jwks_body(key: new_key, kid: "new-kid"))["keys"] }.to_json
    allow(self).to receive(:google_jwks_body).and_return(rotated)
    travel 2.minutes do
      expect(verify(token)).to be_ok
    end
  end
end
