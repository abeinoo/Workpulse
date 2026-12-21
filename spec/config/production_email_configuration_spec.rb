require "rails_helper"

# Production email (Resend) is live for 3asb email sign-in only, and secrets stay
# out of tracked files (docs/operations/resend_email_configuration.md).
RSpec.describe "Production email configuration" do
  def messaging_for(env_name, from: nil)
    previous = ENV["RESEND_FROM_EMAIL"]
    from ? ENV["RESEND_FROM_EMAIL"] = from : ENV.delete("RESEND_FROM_EMAIL")
    yaml = YAML.safe_load(ERB.new(Rails.root.join("config/messaging.yml").read).result, aliases: true)
    yaml.fetch("shared").deep_merge(yaml.fetch(env_name, {})).dig("channels", "email")
  ensure
    previous ? ENV["RESEND_FROM_EMAIL"] = previous : ENV.delete("RESEND_FROM_EMAIL")
  end

  it "makes the production email channel enabled and live, sending as 3asb <no-reply@3asb.com>" do
    email = messaging_for("production")
    expect(email).to include("adapter" => "email", "enabled" => true, "live" => true, "sender" => "3asb <no-reply@3asb.com>")
    expect(messaging_for("production", from: "Other <x@example.com>")["sender"]).to eq("Other <x@example.com>") # explicit override
  end

  it "leaves development and test email delivery unchanged (fake adapter, no sender)" do
    expect(messaging_for("development", from: "x@3asb.com")).to include("adapter" => "fake", "enabled" => true, "live" => false, "sender" => nil)
    expect(messaging_for("test", from: "x@3asb.com")).to include("adapter" => "fake", "sender" => nil)
    expect(Rails.application.config.action_mailer.delivery_method).to eq(:test)
  end

  describe "development opt-in (DEVELOPMENT_EMAIL_DELIVERY)" do
    def rendered(file, flag)
      previous = ENV["DEVELOPMENT_EMAIL_DELIVERY"]
      flag ? ENV["DEVELOPMENT_EMAIL_DELIVERY"] = flag : ENV.delete("DEVELOPMENT_EMAIL_DELIVERY")
      YAML.safe_load(ERB.new(Rails.root.join(file).read).result, aliases: true)
    ensure
      previous ? ENV["DEVELOPMENT_EMAIL_DELIVERY"] = previous : ENV.delete("DEVELOPMENT_EMAIL_DELIVERY")
    end

    def email_channel(env_name, flag)
      yaml = rendered("config/messaging.yml", flag)
      yaml.fetch("shared").deep_merge(yaml.fetch(env_name, {})).dig("channels", "email")
    end

    it "selects the real adapter, live, with the 3asb sender, and email sign-in, only when opted in" do
      expect(email_channel("development", "resend"))
        .to include("adapter" => "email", "enabled" => true, "live" => true, "sender" => "3asb <no-reply@3asb.com>")
      expect(rendered("config/authentication.yml", "resend").dig("development", "email_otp")).to be(true)

      expect(email_channel("development", nil)).to include("adapter" => "fake", "live" => false, "sender" => nil)
      expect(rendered("config/authentication.yml", nil).dig("development", "email_otp")).to be(false)
    end

    it "never affects test or production, even when the variable is set" do
      expect(email_channel("test", "resend")).to include("adapter" => "fake", "sender" => nil)
      expect(email_channel("production", "resend")).to eq(email_channel("production", nil))
      expect(rendered("config/authentication.yml", "resend")["production"]).to eq(rendered("config/authentication.yml", nil)["production"])
      expect(rendered("config/authentication.yml", "resend").dig("test", "email_otp")).to be(true) # unchanged
      expect(Rails.root.join("config/environments/test.rb").read).not_to include("DevelopmentDelivery", "ResendSmtp")
      expect(Rails.root.join("config/environments/production.rb").read).not_to include("DevelopmentDelivery")
    end
  end

  it "turns email sign-in on in production only, leaving password login on (shared default off)" do
    auth = YAML.safe_load(ERB.new(Rails.root.join("config/authentication.yml").read).result)
    expect(auth.fetch("shared")).to include("email_otp" => false, "password_login" => true)
    expect(auth.fetch("production")).to eq("email_otp" => true)
  end

  it "passes Resend settings to the container only as references, never as values" do
    compose = Rails.root.join("docker-compose.yml").read
    expect(compose).to include("RESEND_API_KEY:       ${RESEND_API_KEY:-}")
    expect(compose).to include("RESEND_FROM_EMAIL:    ${RESEND_FROM_EMAIL:-}")
    expect(compose).not_to match(/\bre_[A-Za-z0-9_]{8,}/) # no Resend key value
    production = Rails.root.join("config/environments/production.rb").read
    expect(production).to include("MailDelivery::ResendSmtp.from_env")
    expect(production).not_to match(/\bre_[A-Za-z0-9_]{8,}/)
  end
end
