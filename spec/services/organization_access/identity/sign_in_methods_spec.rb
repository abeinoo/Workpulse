require "rails_helper"

# docs/architecture/authentication_modernization.md §3, §4, §8.
RSpec.describe "Sign-in method configuration and helpers" do
  describe OrganizationAccess::Identity::SignInMethods do
    def with_config(**values)
      allow(described_class).to receive(:config).and_return(described_class.config.merge(values))
    end

    it "keeps deployed code inactive: email sign-in is off outside the test environment" do
      shared = YAML.safe_load_file(Rails.root.join("config/authentication.yml")).fetch("shared")
      expect(shared).to include("email_otp" => false, "password_login" => true)
    end

    it "needs the switch, encryption and a live email channel for email sign-in" do
      with_config(email_otp: true)
      expect(described_class.email_otp_enabled?).to be(true)

      allow(EncryptionReadiness).to receive(:ready?).and_return(false)
      expect(described_class.email_otp_enabled?).to be(false)

      allow(EncryptionReadiness).to receive(:ready?).and_return(true)
      with_config(email_otp: false)
      expect(described_class.email_otp_enabled?).to be(false)
    end

    it "keeps password login on unless explicitly switched off, and parses the sunset date" do
      with_config(password_login: nil, password_login_sunset: nil)
      expect(described_class.password_login_enabled?).to be(true)
      expect(described_class.password_login_sunset).to be_nil

      with_config(password_login: false, password_login_sunset: "2027-06-30")
      expect(described_class.password_login_enabled?).to be(false)
      expect(described_class.password_login_sunset).to eq(Time.utc(2027, 6, 30))
    end
  end

  describe OrganizationAccess::Identity::MailboxKey do
    it "folds case, +tags and Gmail dots into one mailbox, for rate limiting only" do
      keys = %w[Mona.Adel@Gmail.com monaadel@gmail.com mona.adel+promo@gmail.com m.o.n.a.adel@googlemail.com]
               .map { |email| described_class.for(email) }
      expect(keys.uniq).to eq([ "monaadel@gmail.com" ])
      expect(described_class.for("first.last+x@corp.example")).to eq("first.last@corp.example")
      expect(described_class.digest("A@b.example")).to eq(described_class.digest("a+1@b.example"))
      expect(described_class.digest("a@b.example")).not_to include("a@b.example")
    end
  end

  describe Verification::Policy do
    it "gives sign-in codes 5 minutes on every channel and leaves the other purposes unchanged" do
      expect(described_class.validity("email", "sign_in")).to eq(5.minutes)
      expect(described_class.validity("email", "account_activation")).to eq(10.minutes)
      expect(described_class.validity("sms")).to eq(5.minutes)
      expect(described_class::RESEND_COOLDOWNS.first).to eq(60.seconds)
      expect([ described_class::CODE_LENGTH, described_class::MAX_ATTEMPTS, described_class::MAX_RESENDS ]).to eq([ 6, 5, 3 ])
    end
  end
end
