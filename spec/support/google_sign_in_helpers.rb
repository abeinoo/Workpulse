# Google Sign-In test harness (docs/architecture/google_sign_in.md §12): a
# locally generated RSA key stands in for Google's signing key and the process
# key set is replaced by one whose fetcher returns that key's JWKS. No network,
# no Google credentials. ID tokens are minted with the `jwt` gem.
#
#   include_context "google sign-in"
#   token = google_id_token(nonce: nonce, sub: "1234")
module GoogleSignInHelpers
  WEB_CLIENT = "test-web-client.apps.googleusercontent.com".freeze
  KID = "test-kid-1".freeze

  def self.signing_key = @signing_key ||= OpenSSL::PKey::RSA.generate(2048)
  def self.other_key = @other_key ||= OpenSSL::PKey::RSA.generate(2048)

  def self.jwks_body(key: signing_key, kid: KID)
    { keys: [ JWT::JWK.new(key.public_key, kid: kid).export.merge(alg: "RS256", use: "sig") ] }.to_json
  end

  def google_claims(nonce:, sub: "google-sub-1", **overrides)
    now = Time.current.to_i
    { iss: "https://accounts.google.com", aud: WEB_CLIENT, azp: WEB_CLIENT, sub: sub,
      email: "person@example.com", email_verified: true, iat: now, exp: now + 3600, nonce: nonce }
      .merge(overrides).compact
  end

  def google_id_token(nonce:, sub: "google-sub-1", key: GoogleSignInHelpers.signing_key, kid: KID,
                      algorithm: "RS256", **overrides)
    JWT.encode(google_claims(nonce: nonce, sub: sub, **overrides), key, algorithm, { kid: kid })
  end

  def google_nonce(purpose: "sign_in", user: nil)
    OrganizationAccess::Identity::Google::Nonces.issue!(purpose: purpose, user: user).nonce
  end

  def link_google!(user, sub: "google-sub-1", email: "person@example.com")
    ExternalIdentity.create!(business_id: user.business_id, user: user, provider: "google", subject: sub,
                             email: email, linked_at: Time.current)
  end
end

RSpec.shared_context "google sign-in" do
  include GoogleSignInHelpers

  let(:google_jwks_fetches) { [] }
  let(:google_jwks_body) { GoogleSignInHelpers.jwks_body }

  around do |example|
    original = OrganizationAccess::Identity::Google::KeySet.shared
    fetches = google_jwks_fetches
    body = -> { google_jwks_body }
    OrganizationAccess::Identity::Google::KeySet.shared = OrganizationAccess::Identity::Google::KeySet.new(
      fetcher: -> { fetches << Time.current; [ body.call, "public, max-age=3600" ] }
    )
    example.run
  ensure
    OrganizationAccess::Identity::Google::KeySet.shared = original
  end
end
