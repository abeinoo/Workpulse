module OrganizationAccess
  module Identity
    module Google
      # Re-authentication for link / unlink (G-2): the account's current
      # password, checked with Devise exactly as the password login checks it.
      # An account without a password (pending activation) can never pass.
      module PasswordProof
        module_function

        def valid?(user, password)
          password = password.to_s
          return false if user.nil? || user.encrypted_password.blank? || password.empty? || password.length > 128

          user.valid_password?(password)
        end
      end
    end
  end
end
