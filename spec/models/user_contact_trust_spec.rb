require "rails_helper"

RSpec.describe User, "contact trust and OTP grants" do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG") }
  let(:user) { create(:user, business: business, phone_number: "01012345678", email: "a@example.com") }

  describe "trust invariant (TQ-1)" do
    it "makes new contacts unverified" do
      expect(user.contact_status(:phone_number)).to eq("unverified")
      expect(user.contact_status(:email)).to eq("unverified")
    end

    it "makes a changed contact unverified and clears its verification time" do
      user.update_columns(phone_number_status: "verified", phone_number_verified_at: Time.current)
      user.reload.update!(phone_number: "01099999999")
      expect(user.reload).to have_attributes(phone_number_status: "unverified", phone_number_verified_at: nil)
    end

    it "downgrades a legacy contact on change (an admin edit never inherits recoverability, D12)" do
      user.update_columns(email_status: "legacy")
      user.reload.update!(email: "b@example.com")
      expect(user.reload.email_status).to eq("unverified")
      expect(user.contact_recoverable?(:email)).to be(false)
    end

    it "clears the state when the contact is removed" do
      user.update!(email: nil)
      expect(user.reload.email_status).to be_nil
      expect(user.contact_status(:email)).to be_nil
    end

    it "leaves an unchanged contact alone on other saves" do
      user.update_columns(phone_number_status: "legacy")
      user.reload.update!(first_name: "Renamed")
      expect(user.reload.phone_number_status).to eq("legacy")
    end

    it "treats a value without a recorded state as unverified" do
      user.update_columns(phone_number_status: nil)
      expect(user.reload.contact_status(:phone_number)).to eq("unverified")
    end

    it "only lets legacy and verified contacts recover (D2)" do
      %w[legacy verified].each do |state|
        user.update_columns(phone_number_status: state)
        expect(user.reload.contact_recoverable?(:phone_number)).to be(true)
      end
      user.update_columns(phone_number_status: "unverified")
      expect(user.reload.contact_recoverable?(:phone_number)).to be(false)
    end

    it "stores a proved new value as verified through assign_verified_contact" do
      user.assign_verified_contact(:email, "new@example.com")
      user.save!
      expect(user.reload).to have_attributes(email: "new@example.com", email_status: "verified")
      expect(user.email_verified_at).to be_present
      user.update!(email: "other@example.com")
      expect(user.reload.email_status).to eq("unverified")
    end
  end

  describe "OTP grants (generates_token_for, §5.8)" do
    %i[password_recovery].each do |purpose|
      context purpose.to_s do
        let(:token) { user.generate_token_for(purpose) }

        it "resolves within 10 minutes and not after" do
          expect(User.find_by_token_for(purpose, token)).to eq(user)
          travel 11.minutes do
            expect(User.find_by_token_for(purpose, token)).to be_nil
          end
        end

        it "is purpose-bound" do
          # The only other grant purpose (account_activation) was retired on
          # 2026-12-27; a retired or unknown purpose never resolves a token.
          expect { User.find_by_token_for(:account_activation, token) }.to raise_error(KeyError)
        end

        it "dies when the password changes (single use)" do
          token
          user.update!(password: "new-password-1", password_confirmation: "new-password-1")
          expect(User.find_by_token_for(purpose, token)).to be_nil
        end

        it "dies on deactivation (D16)" do
          token
          user.update!(active: false)
          expect(User.find_by_token_for(purpose, token)).to be_nil
        end

        it "dies on a contact change (D16)" do
          token
          user.update!(phone_number: "01099999999")
          expect(User.find_by_token_for(purpose, token)).to be_nil
        end
      end
    end
  end

  describe "D16 challenge invalidation" do
    def open_challenge
      perform_enqueued_jobs do
        Verification.issue(purpose: "contact_verification", channel: "sms", destination: "+201012345678",
                           locale: "en", subject: user, business_id: business.id)
      end
      Verification::Challenge.last
    end

    it "cancels open challenges on deactivation" do
      challenge = open_challenge
      user.update!(active: false)
      expect(challenge.reload).to have_attributes(status: "cancelled", cancel_reason: "deactivated", destination: nil)
    end

    it "cancels open challenges through the account toggle (row-locked)" do
      challenge = open_challenge
      actor = create(:user, :owner, business: business)
      OrganizationAccess::Accounts.toggle_active!(actor: actor, user: user)
      expect(challenge.reload.cancel_reason).to eq("deactivated")
    end

    it "cancels open challenges on a contact change" do
      challenge = open_challenge
      user.update!(email: "changed@example.com")
      expect(challenge.reload).to have_attributes(status: "cancelled", cancel_reason: "contact_changed")
    end

    it "does not touch challenges on unrelated saves or of other users" do
      challenge = open_challenge
      user.update!(first_name: "Other")
      create(:user, business: business).update!(active: false)
      expect(challenge.reload.status).to eq("pending")
    end
  end
end
