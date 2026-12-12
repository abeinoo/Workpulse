module OrganizationAccess
  module Identity
    # Step 2 of the web sign-in (SEC-SIGNIN-1,
    # docs/security/web_sign_in_identifier_branching_decision.md): decides which
    # screen follows the typed phone number or email. Read-only — it never
    # creates or changes an account.
    #
    #   :password          — an active account that can sign in (Devise
    #                        `active_for_authentication?` and a password set).
    #   :new_to_work_pulse — everything else: unknown, deactivated, pending
    #                        registration, or an ambiguous phone match. These are
    #                        deliberately one answer, so only "can sign in" is
    #                        disclosed, never the account's status or details.
    #
    # Sweep guard: once an IP has looked up more than SWEEP_LIMIT distinct
    # identifiers within SWEEP_WINDOW, every identifier from it gets :password
    # (no disclosure, and nobody is locked out of signing in). Repeats count
    # once, so a branch's staff on one shared IP are not penalised. Cache keys
    # hold digests only.
    module SignInResolution
      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

      SWEEP_LIMIT  = 30
      SWEEP_WINDOW = 1.hour

      module_function

      def call(identifier:, ip:)
        typed = identifier.to_s.strip
        return Result.new(ok: false, error: :invalid_identifier) unless plausible?(typed)
        return Result.new(ok: true, record: :password) if sweeping?(ip: ip, typed: typed)

        Result.new(ok: true, record: can_sign_in?(AccountLookup.find(typed)) ? :password : :new_to_work_pulse)
      end

      def can_sign_in?(user)
        user.present? && user.encrypted_password.present? && user.active_for_authentication?
      end

      # Shape only, independent of any account (the OTP starts' rule).
      def plausible?(typed)
        typed.present? && AnonymousChallenge.plausible?(typed, Destination.kind_of(typed))
      end

      def sweeping?(ip:, typed:)
        ip_key = digest(ip)
        id_key = digest(AnonymousChallenge.lookup_key(typed))
        counter = "sign-in-lookup:distinct:#{ip_key}"
        first_time = Rails.cache.write("sign-in-lookup:seen:#{ip_key}:#{id_key}", true,
                                       expires_in: SWEEP_WINDOW, unless_exist: true)
        distinct = if first_time
          Api::RateLimitStore.increment(counter, 1, expires_in: SWEEP_WINDOW).to_i
        else
          Rails.cache.read(counter).to_i
        end
        distinct > SWEEP_LIMIT
      end

      def digest(value) = Digest::SHA256.hexdigest(value.to_s)
    end
  end
end
