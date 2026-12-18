require "net/http"

module OrganizationAccess
  module Identity
    module Google
      # Google's published OIDC signing keys (JWKS), for the `jwt` gem's key
      # finder. This class only DOWNLOADS and CACHES public keys; every
      # signature and claim check is done by the `jwt` library
      # (IdTokenVerifier). No cryptography is implemented here.
      #
      # Rules (docs/architecture/google_sign_in.md §5):
      # * one HTTPS GET (TLS verified) with short timeouts (2 s connect, 3 s
      #   read), a 5 s overall deadline and a 64 KiB body cap enforced while
      #   streaming, so a slow or broken Google endpoint cannot hold request
      #   threads;
      # * after a failed fetch, no new fetch is attempted for 30 seconds: during
      #   an outage requests are answered at once (stale known keys or
      #   Unavailable) instead of each waiting for a timeout behind the lock;
      # * cached in process for Google's Cache-Control max-age, clamped to
      #   5 minutes … 24 hours (1 hour when absent);
      # * only RSA signing keys with a kid are kept (alg RS256 or absent);
      # * a token signed with a kid the cache does not know triggers at most
      #   one refetch per minute. If that refetch fails, the token is refused
      #   as unavailable — an UNKNOWN key is never accepted (owner requirement
      #   5, 2026-12-18);
      # * if a scheduled refresh fails, keys the cache already knows stay usable
      #   for at most 6 hours past their expiry (Google publishes keys well
      #   before use and retires them well after); after that, Unavailable.
      #
      # Nothing about the response body is ever logged.
      class KeySet
        OPEN_TIMEOUT  = 2
        READ_TIMEOUT  = 3
        MAX_BODY      = 64 * 1024
        DEFAULT_TTL   = 1.hour
        MIN_TTL       = 5.minutes
        MAX_TTL       = 24.hours
        STALE_GRACE   = 6.hours
        REFETCH_AFTER = 1.minute
        RETRY_AFTER_FAILURE = 30.seconds
        DEADLINE      = 5 # seconds, whole download

        class FetchFailed < StandardError; end

        Entry = Data.define(:jwks, :kids, :fresh_until)

        # Default HTTPS fetcher: returns [body, cache_control_header] or raises
        # FetchFailed. Replaced by a stub in tests (no network in CI).
        HttpFetcher = lambda do
          uri = URI(JWKS_URI)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          body = +""
          cache_control = nil
          Net::HTTP.start(uri.host, uri.port, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER,
                                              open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT,
                                              write_timeout: READ_TIMEOUT) do |http|
            http.request(Net::HTTP::Get.new(uri, "Accept" => "application/json")) do |response|
              raise FetchFailed, "status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

              cache_control = response["Cache-Control"]
              response.read_body do |chunk|
                body << chunk
                raise FetchFailed, "body too large" if body.bytesize > MAX_BODY
                raise FetchFailed, "deadline exceeded" if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > DEADLINE
              end
            end
          end
          [ body, cache_control ]
        rescue FetchFailed
          raise
        rescue StandardError => e
          raise FetchFailed, e.class.name
        end

        class << self
          def shared = @shared ||= new

          # Tests (and only tests) swap the process-wide instance.
          attr_writer :shared
        end

        def initialize(fetcher: HttpFetcher, clock: -> { Time.current })
          @fetcher = fetcher
          @clock = clock
          @mutex = Mutex.new
          @entry = nil
          @last_attempt_at = nil
          @last_failure_at = nil
        end

        # The loader the `jwt` gem calls (`jwks:` option). Its second call for
        # one token carries kid_not_found: true.
        def loader
          ->(options) { options[:kid_not_found] ? keys_for_unknown_kid : current_keys }
        end

        # Keys for a token whose kid is cached (or before the first fetch).
        def current_keys
          @mutex.synchronize do
            now = @clock.call
            return @entry.jwks if @entry && now < @entry.fresh_until
            return stale_or_unavailable(now) if recently_failed?(now)

            begin
              refresh!(now).jwks
            rescue FetchFailed => e
              failed!(now, e)
              stale_or_unavailable(now)
            end
          end
        end

        # The token's kid is not in the cache: refetch (at most once a minute).
        # A failed refetch never falls back to the cache — an unknown key can
        # only come from Google itself.
        def keys_for_unknown_kid
          @mutex.synchronize do
            now = @clock.call
            if @last_attempt_at && now - @last_attempt_at < REFETCH_AFTER
              # Just fetched: the kid is simply not Google's (refused as invalid
              # by the jwt key finder). After a failure there is no key list to
              # trust, so the answer is Unavailable — never a cached guess.
              raise Unavailable, "Google signing keys unavailable" if @entry.nil? || recently_failed?(now)

              return @entry.jwks
            end

            begin
              refresh!(now).jwks
            rescue FetchFailed => e
              failed!(now, e)
              raise Unavailable, "Google signing keys unavailable"
            end
          end
        end

        private

        def refresh!(now)
          @last_attempt_at = now
          body, cache_control = @fetcher.call
          keys = parse_keys(body)
          raise FetchFailed, "no usable keys" if keys.empty?

          jwks = JWT::JWK::Set.new({ keys: keys })
          @last_failure_at = nil
          @entry = Entry.new(jwks: jwks, kids: keys.map { |k| k[:kid] }, fresh_until: now + ttl_from(cache_control))
        rescue JWT::DecodeError, OpenSSL::PKey::PKeyError, ArgumentError => e
          raise FetchFailed, e.class.name
        end

        def recently_failed?(now) = @last_failure_at && now - @last_failure_at < RETRY_AFTER_FAILURE

        def failed!(now, error)
          @last_failure_at = now
          report_failure(error)
        end

        # Known keys only, and only within the grace period past their expiry.
        def stale_or_unavailable(now)
          return @entry.jwks if @entry && now < @entry.fresh_until + STALE_GRACE

          raise Unavailable, "Google signing keys unavailable"
        end

        def parse_keys(body)
          document = JSON.parse(body.to_s)
          raise FetchFailed, "malformed document" unless document.is_a?(Hash) && document["keys"].is_a?(Array)

          document["keys"].filter_map do |key|
            next unless key.is_a?(Hash) && key["kty"] == "RSA" && key["kid"].is_a?(String) && key["kid"].present?
            next unless key["n"].is_a?(String) && key["e"].is_a?(String)
            next unless key["use"].nil? || key["use"] == "sig"
            next unless key["alg"].nil? || key["alg"] == ALGORITHM

            { kty: "RSA", kid: key["kid"], n: key["n"], e: key["e"], alg: ALGORITHM, use: "sig" }
          end
        rescue JSON::ParserError
          raise FetchFailed, "malformed document"
        end

        def ttl_from(cache_control)
          max_age = cache_control.to_s[/max-age=(\d+)/, 1]
          return DEFAULT_TTL if max_age.nil?

          max_age.to_i.seconds.clamp(MIN_TTL, MAX_TTL)
        end

        def report_failure(error)
          Rails.logger.warn({ event: "google_sign_in.jwks_fetch_failed", error: error.message.to_s.first(80),
                              cached_keys: @entry&.kids&.size || 0 }.to_json)
        end
      end
    end
  end
end
