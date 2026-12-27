# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc, :p256dh, :auth,
  # An upload's own address (signed_id, signed_blob_id), but not assigned_user_id
  /\Asigned_/,
  # What someone signs in with once: two-factor, `dobase login`, a connection's authorization
  /\A(user_|device_)?code\z/, :code_verifier
]
