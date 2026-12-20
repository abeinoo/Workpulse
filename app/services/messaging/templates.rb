module Messaging
  # Renders a caller-named template for a channel and locale from the locale
  # files: messaging.templates.<template>.<channel>.body (and .subject for
  # email). A missing template is a programming error and raises.
  module Templates
    class Missing < StandardError; end

    # locale: the locale the message was rendered in (email adapters render a
    # designed HTML part in the same language); nil when built by hand.
    Message = Data.define(:subject, :body, :template, :variables, :locale) do
      def initialize(subject:, body:, template:, variables:, locale: nil) = super
    end

    module_function

    def render(template:, channel:, locale:, variables:)
      scope = [ :messaging, :templates, template.to_sym, channel.to_sym ]
      locale = I18n.available_locales.include?(locale.to_s.to_sym) ? locale : I18n.default_locale
      body = I18n.t(:body, scope: scope, locale: locale, **variables.symbolize_keys, raise: true)
      subject = channel.to_s == "email" ? I18n.t(:subject, scope: scope, locale: locale, **variables.symbolize_keys, raise: true) : nil
      # I18n skips interpolation entirely when no values are given, so a
      # placeholder left in the text means a missing variable.
      raise I18n::MissingTranslationData.new(locale, template) if [ body, subject ].compact.any? { |t| t.match?(/%\{\w+\}/) }

      Message.new(subject: subject, body: body, template: template.to_s, variables: variables, locale: locale.to_s)
    rescue I18n::MissingTranslationData, I18n::MissingInterpolationArgument
      # cause: nil — the I18n error's message quotes the variables (which may hold
      # a secret); error reporters would otherwise attach it as the cause.
      raise Missing, "messaging template #{template}/#{channel} is missing or incomplete", cause: nil
    end
  end
end
