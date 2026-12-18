require "rails_helper"

# Google JWKS download and cache (docs/architecture/google_sign_in.md §5).
# The fetcher is a stub; no network.
RSpec.describe OrganizationAccess::Identity::Google::KeySet do
  let(:now) { Time.zone.parse("2026-12-18 10:00:00") }
  let(:clock) { -> { now } }
  let(:calls) { [] }
  let(:responses) { [] }
  let(:fetcher) do
    lambda do
      calls << now
      response = responses.shift || [ GoogleSignInHelpers.jwks_body, "public, max-age=3600" ]
      raise described_class::FetchFailed, "down" if response == :fail

      response
    end
  end
  let(:key_set) { described_class.new(fetcher: fetcher, clock: clock) }

  def kids(set) = set.map { |jwk| jwk[:kid] }

  it "fetches once and serves the cache for Google's max-age" do
    expect(kids(key_set.current_keys)).to eq([ GoogleSignInHelpers::KID ])
    now = self.now
    allow(clock).to receive(:call).and_return(now + 59.minutes)
    key_set.current_keys
    expect(calls.size).to eq(1)
  end

  it "refetches after max-age (clamped to 5 minutes … 24 hours)" do
    responses << [ GoogleSignInHelpers.jwks_body, "max-age=1" ]
    key_set.current_keys
    allow(clock).to receive(:call).and_return(now + 4.minutes)
    key_set.current_keys
    expect(calls.size).to eq(1)
    allow(clock).to receive(:call).and_return(now + 6.minutes)
    key_set.current_keys
    expect(calls.size).to eq(2)
  end

  it "raises Unavailable when the first fetch fails (nothing cached)" do
    responses << :fail
    expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
  end

  it "keeps KNOWN keys for at most 6 hours past expiry when a refresh fails" do
    key_set.current_keys
    responses << :fail << :fail
    allow(clock).to receive(:call).and_return(now + 1.hour + 5.hours)
    expect(kids(key_set.current_keys)).to eq([ GoogleSignInHelpers::KID ])
    allow(clock).to receive(:call).and_return(now + 1.hour + 6.hours + 1.second)
    expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
  end

  it "never answers an unknown kid from the cache when the refetch fails (requirement 5)" do
    key_set.current_keys
    responses << :fail
    allow(clock).to receive(:call).and_return(now + 2.minutes)
    expect { key_set.keys_for_unknown_kid }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
  end

  it "refetches for an unknown kid at most once a minute" do
    key_set.current_keys
    allow(clock).to receive(:call).and_return(now + 30.seconds)
    key_set.keys_for_unknown_kid
    expect(calls.size).to eq(1)
    allow(clock).to receive(:call).and_return(now + 61.seconds)
    key_set.keys_for_unknown_kid
    expect(calls.size).to eq(2)
  end

  it "keeps only RSA signing keys with a kid" do
    rsa = JSON.parse(GoogleSignInHelpers.jwks_body)["keys"].first
    body = { keys: [ rsa, rsa.merge("kid" => "enc", "use" => "enc"), rsa.merge("kid" => "hs", "alg" => "HS256"),
                     { "kty" => "oct", "kid" => "sym", "k" => "c2VjcmV0" }, rsa.except("kid") ] }.to_json
    responses << [ body, "max-age=3600" ]
    expect(kids(key_set.current_keys)).to eq([ GoogleSignInHelpers::KID ])
  end

  it "treats a malformed or empty document as a failed fetch" do
    responses << [ "not json", nil ]
    expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
    responses << [ { keys: [] }.to_json, nil ]
    allow(clock).to receive(:call).and_return(now + 2.minutes)
    expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
  end

  it "logs a failed fetch without the response body" do
    responses << :fail
    expect(Rails.logger).to receive(:warn).with(a_string_including("google_sign_in.jwks_fetch_failed"))
    expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
  end

  describe "during an outage (no fetch storm behind the lock)" do
    it "serves known keys without refetching for 30 seconds after a failed refresh" do
      key_set.current_keys
      responses << :fail
      allow(clock).to receive(:call).and_return(now + 2.hours)
      key_set.current_keys
      allow(clock).to receive(:call).and_return(now + 2.hours + 20.seconds)
      key_set.current_keys
      expect(calls.size).to eq(2)
      allow(clock).to receive(:call).and_return(now + 2.hours + 31.seconds)
      key_set.current_keys
      expect(calls.size).to eq(3)
    end

    it "answers Unavailable at once, without a new fetch, when nothing is cached and the last fetch just failed" do
      responses << :fail
      expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
      expect { key_set.current_keys }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
      expect { key_set.keys_for_unknown_kid }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
      expect(calls.size).to eq(1)
    end

    it "never answers an unknown kid from stale keys right after a failed refresh" do
      key_set.current_keys
      responses << :fail
      allow(clock).to receive(:call).and_return(now + 2.hours)
      key_set.current_keys # stale known keys, refresh failed
      expect { key_set.keys_for_unknown_kid }.to raise_error(OrganizationAccess::Identity::Google::Unavailable)
      expect(calls.size).to eq(2)
    end
  end

  describe "HttpFetcher" do
    let(:http) { instance_double(Net::HTTP) }

    def stub_response(chunks:, code: "200", klass: Net::HTTPOK)
      response = klass.new("1.1", code, "OK")
      response["Cache-Control"] = "public, max-age=21600"
      allow(response).to receive(:read_body) { |&block| chunks.each { |chunk| block.call(chunk) } }
      allow(http).to receive(:request).and_yield(response)
      expect(Net::HTTP).to receive(:start)
        .with("www.googleapis.com", 443, hash_including(use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER,
                                                        open_timeout: 2, read_timeout: 3))
        .and_yield(http)
    end

    it "returns the body and Cache-Control over verified TLS with short timeouts" do
      stub_response(chunks: [ '{"keys":', "[]}" ])
      expect(described_class::HttpFetcher.call).to eq([ '{"keys":[]}', "public, max-age=21600" ])
    end

    it "stops reading once the body exceeds 64 KiB" do
      stub_response(chunks: Array.new(3) { "x" * 30_000 })
      expect { described_class::HttpFetcher.call }.to raise_error(described_class::FetchFailed, "body too large")
    end

    it "stops reading after the overall deadline" do
      stub_response(chunks: [ "a", "b" ])
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(0.0, 6.0)
      expect { described_class::HttpFetcher.call }.to raise_error(described_class::FetchFailed, "deadline exceeded")
    end

    it "refuses a non-200 answer" do
      stub_response(chunks: [], code: "503", klass: Net::HTTPServiceUnavailable)
      expect { described_class::HttpFetcher.call }.to raise_error(described_class::FetchFailed, "status 503")
    end

    it "wraps network errors" do
      allow(Net::HTTP).to receive(:start).and_raise(Net::OpenTimeout)
      expect { described_class::HttpFetcher.call }.to raise_error(described_class::FetchFailed, "Net::OpenTimeout")
    end
  end
end
