require "rails_helper"

RSpec.describe OrganizationAccess::Identity::SignInEligibility do
  describe ".account_for_email" do
    let!(:user) { create(:user, email: "mona.adel@example.com") }

    it "finds the one account case-insensitively, or nil" do
      expect(described_class.account_for_email("Mona.Adel@Example.com")).to eq(user)
      expect(described_class.account_for_email("nobody@example.com")).to be_nil
      expect(described_class.account_for_email(nil)).to be_nil
      expect(described_class.account_for_email("")).to be_nil
    end

    it "raises AmbiguousEmail — never returns the first — when two accounts match case-insensitively" do
      other = create(:user, email: "placeholder@example.com")
      # Only a raw write can create this (the model lower-cases emails; the index is case-sensitive).
      User.connection.exec_update("UPDATE users SET email = $1 WHERE id = $2", "spec", [ "MONA.ADEL@example.com", other.id ])
      expect { described_class.account_for_email("mona.adel@example.com") }
        .to raise_error(described_class::AmbiguousEmail) { |e| expect(e.message).not_to include("mona") }
    end
  end
end
