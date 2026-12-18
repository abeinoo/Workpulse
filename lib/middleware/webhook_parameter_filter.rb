module Middleware
  # Provider webhooks (Webhooks::MetaWhatsappController) carry phone numbers,
  # message ids and user message text in their JSON body, and the GET
  # handshake carries the verify token in the query string. Rails logs request
  # parameters ("Parameters: …") and the request path through the
  # application's parameter filter; for these paths that filter is replaced by
  # one that hides EVERY value, so no webhook content reaches the logs. Other
  # paths keep config.filter_parameters unchanged. The path is compared in the
  # router's normalized form, so `//webhooks/...` is filtered like `/webhooks/...`.
  class WebhookParameterFilter
    PATH_PREFIX = "/webhooks/".freeze
    FILTER_EVERYTHING = [ /./ ].freeze

    def initialize(app)
      @app = app
    end

    def call(env)
      env["action_dispatch.parameter_filter"] = FILTER_EVERYTHING if webhook_path?(env["PATH_INFO"])
      @app.call(env)
    end

    private

    def webhook_path?(path_info)
      "#{ActionDispatch::Journey::Router::Utils.normalize_path(path_info.to_s)}/".start_with?(PATH_PREFIX)
    end
  end
end
