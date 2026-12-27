# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  # Personal identifiers: API/web login identifier (email or phone), phone
  # numbers, national ID numbers, and credentials sent as params.
  :login, :phone, :identity_card, :national_id, :authorization,
  # API token sign-in: the client's install id (token values are covered by :token).
  :install_id,
  # One-time codes (OTP design §12): `otp_code` is already covered by :otp; a
  # bare `code` parameter is filtered by exact name (a partial :code would also
  # hide employee_code, country_code, … and change model #inspect output).
  /\Acode\z/i,
  # Google Sign-In: the single-use OIDC nonce (the ID token is covered by :token).
  :nonce,
  # Account invitations: the link's ?invitation=<token> parameter, should it ever
  # reach Rails (the API's invitation_token / activation_token are covered by :token).
  /\Ainvitation\z/i
]
