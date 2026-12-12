module OrganizationAccess
  module Identity
    # Step 1 of the web sign-in (SEC-SIGNIN-1) as typed: a phone number with
    # one of the offered country codes, or an email. Builds what the lookup
    # uses — never touches an account.
    #
    # Phones: only COUNTRIES may be used. The national number is combined with
    # the chosen dialling code (a leading trunk 0 dropped), so "01012345678"
    # with Egypt becomes +201012345678. A number typed with its own +20 / +966
    # (or 0020 / 00966) prefix is taken as is, as is the selected country's
    # code typed without "+" in front of a full mobile number; any other
    # international prefix is refused. Stored numbers are never rewritten: `candidates` lists the
    # international form first and the national 0-form second, so an account
    # stored in either form is found through the existing PhoneNumber lookup.
    module SignInIdentifier
      # mobile: national mobile length without the trunk 0 (Egypt 1X XXXX XXXX,
      # Saudi Arabia 5X XXX XXXX) — used only to recognise a code typed
      # without "+" (201012345678).
      COUNTRIES = { "EG" => { dial: "20", flag: "🇪🇬", mobile: 10 }, "SA" => { dial: "966", flag: "🇸🇦", mobile: 9 } }.freeze
      DEFAULT_COUNTRY = "EG".freeze
      MODES = %w[phone email].freeze

      EASTERN_DIGITS = "٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹".freeze
      ASCII_DIGITS   = ("0123456789" * 2).freeze

      Identifier = Struct.new(:kind, :display, :candidates, :country, :phone, :email, keyword_init: true) do
        def login = candidates.first
      end

      module_function

      def mode(value) = MODES.include?(value.to_s) ? value.to_s : "phone"

      def country(value) = COUNTRIES.key?(value.to_s) ? value.to_s : DEFAULT_COUNTRY

      def countries = COUNTRIES.map { |code, data| { code: code, dial: data[:dial], flag: data[:flag] } }

      # nil when the input cannot be an identifier (shape only, independent of
      # any account).
      def build(mode:, country: nil, phone: nil, email: nil)
        mode.to_s == "email" ? build_email(email) : build_phone(country, phone)
      end

      def build_email(value)
        typed = value.to_s.strip
        return nil unless typed.match?(URI::MailTo::EMAIL_REGEXP)

        Identifier.new(kind: :email, display: typed, candidates: [ typed ], email: typed)
      end

      def build_phone(country_code, value)
        typed = value.to_s.strip
        return nil unless COUNTRIES.key?(country_code.to_s)

        digits = typed.tr(EASTERN_DIGITS, ASCII_DIGITS).gsub(/[^\d+]/, "")
        country_code, national = split(country_code.to_s, digits)
        return nil if national.nil? || !national.length.between?(7, 12)

        dial = COUNTRIES.fetch(country_code)[:dial]
        Identifier.new(kind: :phone, display: "+#{dial} #{national}", candidates: [ "+#{dial}#{national}", "0#{national}" ],
                       country: country_code, phone: typed)
      end

      # [country, national number without trunk 0], or [_, nil] when refused.
      def split(country_code, digits)
        international = if digits.start_with?("+") then digits.delete_prefix("+")
        elsif digits.start_with?("00") then digits.delete_prefix("00")
        end
        return [ country_code, national(country_code, digits.delete("+")) ] unless international

        code, data = COUNTRIES.find { |_, d| international.start_with?(d[:dial]) }
        return [ country_code, nil ] unless code

        [ code, international.delete_prefix(data[:dial]).delete_prefix("0").presence ]
      end

      def national(country_code, digits)
        data = COUNTRIES.fetch(country_code)
        bare = digits.delete_prefix(data[:dial])
        return bare if digits.start_with?(data[:dial]) && bare.length == data[:mobile]

        digits.delete_prefix("0").presence
      end

      # Throttle key: what was typed, reduced to one identity in any format,
      # whether or not it is a valid identifier. Never names an account.
      def rate_limit_key(mode:, country: nil, phone: nil, email: nil)
        identifier = build(mode: mode, country: country, phone: phone, email: email)
        return AnonymousChallenge.lookup_key(identifier.login) if identifier

        mode.to_s == "email" ? "email:#{email.to_s.strip.downcase}" : "phone:#{country}:#{phone.to_s.gsub(/\D/, '')}"
      end
    end
  end
end
