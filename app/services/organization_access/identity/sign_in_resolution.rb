module OrganizationAccess
  module Identity
    # Step 2 of the web sign-in (SEC-SIGNIN-1,
    # docs/security/web_sign_in_identifier_branching_decision.md): decides which
    # screen follows the identifier built by SignInIdentifier. Read-only — it
    # never creates or changes an account.
    #
    #   screen :password          — an active account that can sign in (Devise
    #                               `active_for_authentication?` and a password
    #                               set); `login` is the candidate form that
    #                               found it, so Devise authenticates that same
    #                               account from the password screen.
    #   screen :new_to_work_pulse — everything else: unknown, deactivated,
    #                               pending registration, or ambiguous (an
    #                               ambiguous phone, or candidate forms finding
    #                               different accounts — never an arbitrary one).
    #                               One answer, so only "can sign in" is
    #                               disclosed, never status or details.
    #
    # Sweep guard: once an IP has looked up more than SWEEP_LIMIT distinct
    # identifiers within SWEEP_WINDOW, every identifier from it gets :password
    # (no disclosure, and nobody is locked out of signing in). Repeats count
    # once, so a branch's staff on one shared IP are not penalised. Cache keys
    # hold digests only.
    module SignInResolution
      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }
      Resolution = Struct.new(:screen, :login, keyword_init: true)

      SWEEP_LIMIT  = 30
      SWEEP_WINDOW = 1.hour

      module_function

      # identifier: a SignInIdentifier::Identifier, or nil when step 1's input
      # had no valid shape.
      def call(identifier:, ip:)
        return Result.new(ok: false, error: :invalid_identifier) if identifier.nil?
        return found(:password, identifier.login) if sweeping?(ip: ip, typed: identifier.login)

        login, user = single_account(identifier.candidates)
        can_sign_in?(user) ? found(:password, login) : found(:new_to_work_pulse, identifier.login)
      end

      # [candidate that found it, account] when the candidates find exactly one
      # account; [nil, nil] for none or more than one, including a phone that
      # several accounts hold in equivalent forms.
      def single_account(candidates)
        return [ nil, nil ] if candidates.any? { |candidate| AccountLookup.ambiguous_phone?(candidate) }

        matches = candidates.uniq.filter_map { |candidate| (user = AccountLookup.find(candidate)) && [ candidate, user ] }
        matches.map(&:last).uniq.one? ? matches.first : [ nil, nil ]
      end

      def found(screen, login) = Result.new(ok: true, record: Resolution.new(screen: screen, login: login))

      def can_sign_in?(user)
        user.present? && user.encrypted_password.present? && user.active_for_authentication?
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
