require_relative "boot"

require "rails/all"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module WorkPulse
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets development mail_delivery middleware tasks])

    # Provider webhooks: no request parameter value reaches the logs.
    require_relative "../lib/middleware/webhook_parameter_filter"
    config.middleware.insert_before 0, Middleware::WebhookParameterFilter
    # Meta WhatsApp webhook: body-size limit and no body parsing before the
    # HMAC check, ahead of every middleware that could read the body.
    require_relative "../lib/middleware/webhook_request_guard"
    config.middleware.insert_after Middleware::WebhookParameterFilter, Middleware::WebhookRequestGuard

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    config.i18n.available_locales = %i[en ar]
    config.i18n.default_locale    = :en
    config.i18n.fallbacks         = true
  end
end
