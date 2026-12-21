require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :cloudflare

  # Thruster / Nginx sits in front of Puma and terminates SSL.
  config.assume_ssl = true
  config.force_ssl  = false
  config.action_controller.forgery_protection_origin_check = false
  # The /up health-check endpoint must be reachable over plain HTTP so the
  # Docker HEALTHCHECK and load-balancer probes work before TLS is set up.
  config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }

  # Ignore bad email addresses and do not raise email delivery errors.
  # Set this to true and configure the email server for immediate delivery to raise delivery errors.
  # config.action_mailer.raise_delivery_errors = false

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: ENV.fetch("APP_HOST", "example.com") }

  # Outgoing email through Resend SMTP (docs/operations/resend_email_configuration.md),
  # only when RESEND_API_KEY is present in the environment (server .env via
  # docker-compose.yml). Without it nothing changes. Delivery errors raise so a
  # failed send is recorded as failed, never as sent. This does NOT activate the
  # email channel: config/messaging.yml keeps it enabled: false / live: false.
  require_relative "../../lib/mail_delivery/resend_smtp"
  if (resend = MailDelivery::ResendSmtp.from_env)
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = resend.smtp_settings
    config.action_mailer.raise_delivery_errors = true
  end

  # Active Record encryption keys from the server environment (ACTIVE_RECORD_ENCRYPTION_*,
  # all three or none; lib/deployment/encryption_env_keys.rb), so production keys never
  # enter Git. Unset: Rails keeps reading credentials active_record_encryption.*.
  require_relative "../../lib/deployment/encryption_env_keys"
  Deployment::EncryptionEnvKeys.apply(config.active_record.encryption)

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  # config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
