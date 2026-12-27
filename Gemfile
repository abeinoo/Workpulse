source "https://rubygems.org"

ruby file: ".ruby-version"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.3"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use PostgreSQL as the database for Active Record
gem "pg", "~> 1.5"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem "importmap-rails"
# Hotwire's SPA-like page accelerator [https://turbo.hotwired.dev]
gem "turbo-rails"
# Hotwire's modest JavaScript framework [https://stimulus.hotwired.dev]
gem "stimulus-rails"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
gem "jbuilder"
gem "devise"
gem "pundit"
# Google Sign-In: OIDC ID-token signature and claim verification (docs/architecture/google_sign_in.md).
gem "jwt", "~> 3.1"
gem "phonelib"
# Server-side QR codes for business registration links (OTP TQ-7)
gem "rqrcode", "~> 3.1"
gem "csv"

# Read Excel spreadsheets (.xlsx, .xls) for bank statement imports
gem "roo", "~> 3.0"
gem "roo-xls"

# Write .xlsx workbooks for report exports
gem "caxlsx"

# Write ZIP archives (National ID photo export, Employee::Export::IdDocumentExporter).
# Already in the bundle through caxlsx / roo; declared directly because the app uses it.
gem "rubyzip", "~> 3.0", require: "zip"

# Render HTML views to PDF via headless Chrome, for report exports
gem "grover"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache, Active Job, and Action Cable
gem "solid_cache"
gem "solid_queue"
gem "solid_cable"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# YAML parser. Pinned explicitly (security, 2026-12-24): rdoc 8 no longer depends
# on it, so without this line the lockfile would drop it and the app would load
# the default gem bundled with Ruby 4.0.10 (psych 5.3.1, vulnerable to
# GHSA-cc8r-2g8f-7gh9, GHSA-g66p-mmhj-j648 and GHSA-jq8v-72r3-49jr).
gem "psych", "~> 5.5", ">= 5.5.4"

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org]
gem "kamal", require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem "thruster", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
# image_processing 2.x makes the processor a soft dependency: the libvips
# binding (Active Storage's :vips processor, the Rails 8.1 default) must be
# listed explicitly. libvips itself comes from the Dockerfile / CI image.
# require: false keeps Bundler.require from loading the binding: where libvips
# is installed, Active Storage loads it at boot (active_storage/vips.rb, its
# analyzer); where it is not (e.g. bin/importmap in CI's scan_js job), Active
# Storage and config/initializers/image_processing.rb rescue the LoadError, so
# the app still boots.
gem "image_processing", "~> 2.2"
gem "ruby-vips", "~> 2.3", require: false

# S3-compatible storage for ActiveStorage (Cloudflare R2 in production)
gem "aws-sdk-s3", require: false

group :development do
  # Load .env file for local environment variables
  gem "dotenv-rails"
end

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"
  gem "byebug"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false

  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "faker"
  gem "shoulda-matchers"
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"
end

group :test do
  # Use system testing [https://guides.rubyonrails.org/testing.html#system-testing]
  gem "capybara"
  gem "selenium-webdriver"
end
