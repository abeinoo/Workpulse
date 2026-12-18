module Webhooks
  # Meta WhatsApp Cloud API webhook (owner decisions D1–D5, 2026-12-17;
  # docs/architecture/otp_channel_fallback.md §6).
  #
  #   GET  /webhooks/meta/whatsapp  subscription handshake: hub.mode=subscribe
  #        and hub.verify_token equal (constant time) to
  #        credentials messaging.meta_whatsapp.webhook_verify_token → 200 with
  #        hub.challenge as text/plain; otherwise an empty 400 / 403.
  #   POST /webhooks/meta/whatsapp  notifications: the RAW body and the
  #        X-Hub-Signature-256 header go to Messaging::StatusCallbacks.ingest,
  #        whose adapter verifies the App Secret HMAC before anything is parsed.
  #        401 invalid / missing signature · 404 not configured · 500 when a
  #        listener failed (Meta retries; listeners are idempotent) · 200
  #        otherwise. Responses are always empty.
  #
  # ActionController::API: no session, no cookies, no CSRF token, no Devise,
  # no Pundit — the provider signature (POST) and the verify token (GET) are
  # the only authentication, and they never stand in for each other. Request
  # parameters (body and query) are filtered out of the logs entirely by
  # Middleware::WebhookParameterFilter. The only log line is an outcome count.
  #
  # Middleware::WebhookRequestGuard runs first: it refuses bodies over 256 KiB
  # (413) before anything reads them and stops Rails from parsing the body at
  # all, so the only parse is the adapter's, after the signature matched. The
  # size check below is a second layer. Neither replaces the reverse proxy's
  # body limit (docs/operations/meta_whatsapp_configuration.md §5).
  #
  # Rate limits: separate buckets for the handshake and for notifications,
  # keyed per client address (#rate_limit_client_ip).
  class MetaWhatsappController < ActionController::API
    ADAPTER        = "meta_whatsapp".freeze
    MAX_BODY_BYTES = 256.kilobytes
    CHALLENGE_FORMAT = /\A[A-Za-z0-9_-]{1,128}\z/

    # Never parse the body into params before the signature is checked.
    wrap_parameters false

    rate_limit to: 30,  within: 1.hour,   only: :verify,  name: "meta-whatsapp-webhook-verify",
               by: -> { rate_limit_client_ip }, store: Api::RateLimitStore, with: -> { head :too_many_requests }
    rate_limit to: 600, within: 1.minute, only: :receive, name: "meta-whatsapp-webhook-receive",
               by: -> { rate_limit_client_ip }, store: Api::RateLimitStore, with: -> { head :too_many_requests }

    def verify
      mode, token, challenge = params.values_at("hub.mode", "hub.verify_token", "hub.challenge").map(&:to_s)
      return head(:bad_request) if [ mode, token, challenge ].any?(&:empty?)

      if mode == "subscribe" && challenge.match?(CHALLENGE_FORMAT) &&
         Messaging::Adapters::MetaWhatsapp.webhook_verify_token_matches?(token)
        render plain: challenge
      else
        head :forbidden
      end
    end

    def receive
      length = request.content_length
      return head(:length_required) if length.nil?
      return head(:content_too_large) if length > MAX_BODY_BYTES
      return head(:unsupported_media_type) unless request.media_type == "application/json"

      outcome = Messaging::StatusCallbacks.ingest(
        adapter_name: ADAPTER, raw_body: request.raw_post.to_s,
        headers: { Messaging::Adapters::MetaWhatsapp::SIGNATURE_HEADER => request.headers["X-Hub-Signature-256"] }
      )
      log(outcome)
      head status_for(outcome)
    end

    private

    # The client a rate-limit bucket belongs to. When the request reached Rails
    # from a trusted proxy (Thruster, behind Nginx — config.action_dispatch
    # .trusted_proxies, Rails' loopback/private default), this is
    # request.remote_ip: the right-most X-Forwarded-For entry that is not a
    # trusted proxy, i.e. the address Nginx itself saw. Entries a client adds
    # to the left of it are ignored. When the direct peer is NOT a trusted
    # proxy, its own address is used and any forwarded header it sent is
    # ignored, so it can neither pick nor rotate its bucket (Rails' remote_ip
    # alone would trust the header in that case). (Contradicting Client-IP and
    # X-Forwarded-For headers never get here: Rails' IP-spoofing check raises
    # in Rails::Rack::Logger first, for every path.)
    def rate_limit_client_ip
      peer = request.remote_addr.to_s
      trusted_proxy?(peer) ? request.remote_ip : peer
    end

    def trusted_proxy?(address)
      ip = IPAddr.new(address).native
      proxies = Rails.application.config.action_dispatch.trusted_proxies || ActionDispatch::RemoteIp::TRUSTED_PROXIES
      Array(proxies).any? { |proxy| proxy.is_a?(IPAddr) ? proxy.include?(ip) : proxy.to_s == address }
    rescue IPAddr::Error
      false
    end

    def status_for(outcome)
      case outcome.status
      when :invalid_signature then :unauthorized
      when :unsupported       then :not_found
      else outcome.listener_errors.positive? ? :internal_server_error : :ok
      end
    end

    def log(outcome)
      Rails.logger.info(
        "meta_whatsapp_webhook outcome=#{outcome.status} recorded=#{outcome.recorded} " \
        "duplicates=#{outcome.duplicates} unknown=#{outcome.unknown} listener_errors=#{outcome.listener_errors}"
      )
    end
  end
end
