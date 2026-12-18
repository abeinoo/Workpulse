module Middleware
  # Front-of-stack guard for the Meta WhatsApp webhook
  # (Webhooks::MetaWhatsappController). Its body is authenticated only by an
  # HMAC over the raw bytes, so nothing may parse it before that check.
  #
  # For GET and POST /webhooks/meta/whatsapp (matched the way the router
  # matches it, so `//webhooks/meta/whatsapp/` is covered too):
  #
  # * a Content-Length above MAX_BODY_BYTES → empty 413; a POST without a
  #   Content-Length → 411; a malformed Content-Length → 400. These are
  #   answered before any other middleware (Rack::MethodOverride included)
  #   or Rails can read or parse the body;
  # * otherwise Rails' request-body parameters are preset to an empty hash, so
  #   ActionDispatch never parses the unauthenticated body. (Without this, the
  #   controller instrumentation parses it for the "Parameters:" log line
  #   before the controller's size and signature checks run.) The controller
  #   reads the raw body for the HMAC; the adapter parses it only after the
  #   signature matches. The GET handshake reads only its query string.
  #
  # This does NOT protect against the cost of receiving a large body: Puma has
  # already read (and buffered) the whole body when any Rack middleware runs.
  # The reverse proxy must refuse oversized bodies before forwarding them
  # (client_max_body_size, docs/operations/meta_whatsapp_configuration.md §5).
  # The controller keeps its own 256 KiB check as a second layer.
  class WebhookRequestGuard
    PATH = "/webhooks/meta/whatsapp".freeze
    MAX_BODY_BYTES = 256 * 1024
    REQUEST_PARAMETERS = "action_dispatch.request.request_parameters".freeze
    DIGITS = /\A\d+\z/

    def initialize(app)
      @app = app
    end

    def call(env)
      return @app.call(env) unless self.class.webhook_path?(env["PATH_INFO"])

      length = env["CONTENT_LENGTH"].to_s
      if length.empty?
        return reject(411, "length_required") if env["REQUEST_METHOD"] == "POST"
      elsif !length.match?(DIGITS)
        return reject(400, "invalid_content_length")
      elsif length.to_i > MAX_BODY_BYTES
        return reject(413, "body_too_large")
      end

      env[REQUEST_PARAMETERS] = {}
      @app.call(env)
    end

    # The router squeezes repeated slashes and drops a trailing one before
    # matching; compare on the same normalized form.
    def self.normalized_path(path_info)
      ActionDispatch::Journey::Router::Utils.normalize_path(path_info.to_s)
    end

    def self.webhook_path?(path_info)
      normalized_path(path_info) == PATH
    end

    private

    # Empty response; the log line names only the reason (no header, query or
    # body value).
    def reject(status, reason)
      Rails.logger.info("meta_whatsapp_webhook rejected status=#{status} reason=#{reason}")
      [ status, { "content-type" => "text/plain", "content-length" => "0" }, [] ]
    end
  end
end
