# Messaging configuration invariants (Messaging::Config.validate!; M-1: SMS and
# WhatsApp share one country allow-list). Every environment refuses to boot on
# a violating config/messaging.yml. Reads only that file — no secret, no
# database — so it also holds while the image is built (asset precompile).
Rails.application.config.after_initialize do
  Messaging::Config.validate!(Rails.application.config_for(:messaging).deep_symbolize_keys)
end
