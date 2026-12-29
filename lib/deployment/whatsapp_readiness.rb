module Deployment
  # Operator readiness report for WhatsApp one-time codes (phone sign-in on
  # https://3asb.com; docs/operations/whatsapp_otp_activation.md):
  #
  #   bin/rails messaging:whatsapp:readiness             local checks only
  #   bin/rails messaging:whatsapp:readiness REMOTE=yes   + read-only Meta Graph API GETs
  #
  # Every line is PASS, FAIL or WARN with a reason. Nothing is written, sent or
  # changed, here or at Meta. Lines never hold a secret, a full phone number or
  # Meta's message text: only presence, formats, statuses, counts and numeric
  # error codes. The remote part makes GET requests only, and only in
  # production (Messaging::Adapters::MetaWhatsapp.network_allowed?).
  #
  # The phone sign-in switch, trusted origin and database-role guard (R26) have
  # their own report: bin/rails otp:phone_sign_in:status.
  module WhatsappReadiness
    Check = Data.define(:status, :name, :detail) do
      def to_s = format("%-4s %-34s %s", status.to_s.upcase, name, detail)
    end

    EXPECTED_MINUTES = 10
    ID_FORMAT = /\A\d{1,32}\z/
    # Meta messaging limit tier → unique recipients per rolling 24 hours.
    TIER_LIMITS = { "TIER_50" => 50, "TIER_250" => 250, "TIER_1K" => 1_000, "TIER_2K" => 2_000,
                    "TIER_10K" => 10_000, "TIER_100K" => 100_000 }.freeze

    module_function

    def report(remote: false)
      checks = local_checks
      checks += remote_checks if remote
      checks
    end

    def ready?(checks) = checks.none? { |check| check.status == :fail }

    # ── local: configuration, credentials (presence only), policy ────────────

    def local_checks
      [ *credential_checks, api_version_check, template_check, validity_check, *channel_checks, encryption_check,
        network_check ]
    end

    def credential_checks
      creds = Rails.application.credentials.dig(:messaging, :meta_whatsapp) || {}
      [
        presence(creds[:access_token], "credentials access_token"),
        format_check(creds[:phone_number_id], ID_FORMAT, "credentials phone_number_id", "digits only"),
        presence(creds[:app_secret], "credentials app_secret", hint: "needed to verify webhook signatures"),
        length_check(creds[:webhook_verify_token], 20, "credentials webhook_verify_token"),
        format_check(creds[:business_account_id], ID_FORMAT, "credentials business_account_id", "digits only",
                     missing: :warn, hint: "needed only for REMOTE=yes")
      ]
    end

    def api_version_check
      value = meta_settings[:api_version].to_s
      if value.match?(Messaging::Adapters::MetaWhatsapp::API_VERSION_FORMAT)
        passed("providers api_version", value)
      else
        failed("providers api_version", value.empty? ? "blank (owner must choose, e.g. vNN.0)" : "malformed")
      end
    end

    # Every application locale needs its own approved template name and Meta
    # language code (Messaging::Adapters::MetaWhatsapp.template_for).
    def template_check
      templates = configured_templates
      missing = templates.select { |_locale, template| template.nil? }.keys
      return failed("template verification_code", "no name or language for #{missing.join(', ')}") if missing.any?

      passed("template verification_code",
             templates.map { |locale, t| "#{locale}→#{t[:name]} (#{t[:language]})" }.join(", "))
    end

    def configured_templates
      I18n.available_locales.map(&:to_s).index_with do |locale|
        Messaging::Adapters::MetaWhatsapp.template_for("verification_code", locale)
      end
    end

    def validity_check
      minutes = Verification::Policy.validity("whatsapp", "sign_in") / 60
      check(minutes == EXPECTED_MINUTES, "whatsapp code validity", "#{minutes.to_i} minutes")
    end

    def channel_checks
      whatsapp = Messaging::Config.channel("whatsapp")
      sms = Messaging::Config.channel("sms")
      budget = whatsapp.daily_budget
      [
        check(whatsapp.adapter_name == "meta_whatsapp", "channel whatsapp adapter", whatsapp.adapter_name),
        check(whatsapp.enabled?, "channel whatsapp enabled", whatsapp.enabled?.to_s),
        check(whatsapp.allowed_countries.any?, "channel whatsapp allowed_countries",
              whatsapp.allowed_countries.any? ? whatsapp.allowed_countries.join(", ") : "empty (never live)"),
        check(budget.positive?, "channel whatsapp daily_budget", "#{budget} attempts per UTC day"),
        check(whatsapp.live_flag, "channel whatsapp live flag", "#{whatsapp.live_flag} (set only after the smoke test)"),
        check(whatsapp.live?, "channel whatsapp live (effective)", whatsapp.live?.to_s),
        Check.new(status: sms.live? ? :pass : :warn, name: "channel sms (fallback)",
                  detail: sms.live? ? "live" : "not live: a WhatsApp failure is not retried by SMS; the user resends")
      ]
    end

    def encryption_check
      missing = EncryptionReadiness.missing
      check(missing.empty?, "active record encryption", missing.empty? ? "keys present" : "missing #{missing.join(', ')}")
    end

    def network_check
      allowed = Messaging::Adapters::MetaWhatsapp.network_allowed?
      check(allowed, "network to Meta", allowed ? "allowed (production)" : "refused outside production")
    end

    # ── remote: read-only Graph API GETs ─────────────────────────────────────

    def remote_checks
      adapter = Messaging::Adapters::MetaWhatsapp
      return [ failed("meta remote checks", "network refused outside production") ] unless adapter.network_allowed?

      waba = adapter.configured_business_account_id
      return [ failed("meta remote checks", "credentials business_account_id missing") ] unless waba.match?(ID_FORMAT)

      [ token_check(adapter), *phone_number_checks(adapter, waba), *template_status_checks(adapter, waba),
        subscription_check(adapter, waba) ]
    end

    def token_check(adapter)
      body = adapter.access_token_facts
      return failed("meta access token", body["error"]) if body["error"]

      data = body["data"] || {}
      scopes = Array(data["scopes"])
      expires = data["expires_at"].to_i
      ok = data["is_valid"] == true && scopes.include?("whatsapp_business_messaging")
      detail = "type=#{data['type']} valid=#{data['is_valid']} expires=#{expires.zero? ? 'never' : Time.zone.at(expires).iso8601} " \
               "messaging_scope=#{scopes.include?('whatsapp_business_messaging')}"
      check(ok, "meta access token", detail)
    end

    def phone_number_checks(adapter, waba)
      body = adapter.graph_get("#{waba}/phone_numbers",
                               fields: "id,display_phone_number,quality_rating,messaging_limit_tier,status,name_status,code_verification_status")
      return [ failed("meta phone number", body["error"]) ] if body["error"]

      numbers = Array(body["data"])
      number = numbers.find { |n| n["id"].to_s == adapter.configured_phone_number_id }
      unless number
        return [ failed("meta phone number id", "credentials phone_number_id is not one of the #{numbers.size} number(s) " \
                                              "of this WhatsApp Business Account") ]
      end

      tier = number["messaging_limit_tier"].to_s
      limit = TIER_LIMITS[tier]
      budget = Messaging::Config.channel("whatsapp").daily_budget
      [
        passed("meta phone number id", "belongs to the account (#{mask(number['display_phone_number'])})"),
        check(number["status"] == "CONNECTED", "meta phone number status", number["status"].to_s),
        Check.new(status: %w[GREEN UNKNOWN].include?(number["quality_rating"]) ? :pass : :warn,
                  name: "meta phone number quality", detail: number["quality_rating"].to_s),
        Check.new(status: limit && budget <= limit ? :pass : :warn, name: "meta messaging limit",
                  detail: "#{tier.presence || 'unknown'}; whatsapp daily_budget #{budget}" \
                          "#{limit && budget > limit ? " exceeds #{limit} recipients/24h" : ''}")
      ]
    end

    # One GET per distinct template name (each locale may use its own).
    def template_status_checks(adapter, waba)
      templates = configured_templates.compact
      return [ failed("meta template", "no template name configured") ] if templates.empty?

      found = {}
      templates.values.map { |t| t[:name] }.uniq.each do |name|
        body = adapter.graph_get("#{waba}/message_templates", name: name, fields: "name,language,status,category,components")
        return [ failed("meta template #{name}", body["error"]) ] if body["error"]

        found[name] = Array(body["data"]).select { |t| t["name"] == name }
      end
      templates.flat_map do |locale, configured|
        code = configured[:language]
        template = found[configured[:name]].find { |t| t["language"] == code }
        next [ failed("meta template #{locale} (#{configured[:name]}, #{code})", "not found") ] unless template

        minutes = expiry_minutes(template)
        [
          check(template["status"] == "APPROVED" && template["category"] == "AUTHENTICATION",
                "meta template #{locale} (#{code})", "#{template['status']} #{template['category']}"),
          Check.new(status: minutes.nil? || minutes == EXPECTED_MINUTES ? (minutes ? :pass : :warn) : :fail,
                    name: "meta template #{locale} expiry",
                    detail: minutes ? "#{minutes} minutes" : "no expiry shown to the user (no code_expiration_minutes)")
        ]
      end
    end

    def subscription_check(adapter, waba)
      body = adapter.graph_get("#{waba}/subscribed_apps")
      return failed("meta webhook subscription", body["error"]) if body["error"]

      count = Array(body["data"]).size
      check(count.positive?, "meta webhook subscription",
            count.positive? ? "#{count} app(s) subscribed" : "no app subscribed: delivery statuses will never arrive")
    end

    # The expiry an authentication template prints (footer or copy-code button URL).
    def expiry_minutes(template)
      components = Array(template["components"])
      footer = components.find { |c| c["type"] == "FOOTER" }
      return footer["code_expiration_minutes"].to_i if footer&.dig("code_expiration_minutes")

      url = components.flat_map { |c| Array(c["buttons"]) }.filter_map { |b| b["url"] }.first.to_s
      value = url[/[?&]code_expiration_minutes=(\d+)/, 1]
      return value.to_i if value

      footer && footer["text"].to_s[/\b(\d+)\b/, 1]&.to_i
    end

    # ── helpers ──────────────────────────────────────────────────────────────

    def meta_settings = Messaging::Config.provider("meta_whatsapp")

    def mask(number) = "•••#{number.to_s.gsub(/\D/, '')[-3..]}"

    def presence(value, name, hint: nil)
      value.present? ? passed(name, "present") : failed(name, [ "missing", hint ].compact.join(": "))
    end

    def format_check(value, pattern, name, expected, missing: :fail, hint: nil)
      return Check.new(status: missing, name: name, detail: [ "missing", hint ].compact.join(": ")) if value.blank?

      value.to_s.match?(pattern) ? passed(name, "present, #{expected}") : failed(name, "present but not #{expected}")
    end

    def length_check(value, minimum, name)
      return failed(name, "missing") if value.blank?

      value.to_s.length >= minimum ? passed(name, "present") : failed(name, "shorter than #{minimum} characters")
    end

    def check(condition, name, detail) = condition ? passed(name, detail) : failed(name, detail)
    def passed(name, detail) = Check.new(status: :pass, name: name, detail: detail.to_s)
    def failed(name, detail) = Check.new(status: :fail, name: name, detail: detail.to_s)
  end
end
