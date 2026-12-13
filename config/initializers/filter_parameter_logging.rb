# Be sure to restart your server when you modify this file.

# Configure sensitive parameters which will be filtered from the log file.
# Each entry matches any parameter whose name contains it, case-insensitively
# (so :token also covers reset_password_token, stripeToken, access_token,
# refresh_token and so on). The same list is used for model #inspect output
# and for Sentry events (see SentryEventScrubber).
Rails.application.config.filter_parameters += [
  :password,
  :token,
  :secret,
  :_key,
  :crypt,
  :salt,
  :otp,
  :promo_code,
  :PayerID,
  :code_verifier,
  # Promo code redemption and OAuth callbacks send a bare `code` param. Match
  # it exactly so fields like reference_code stay readable in the logs.
  /\Acode\z/i
]

# Document bodies are sent in full on every autosave; logging them is slow for long documents
# and puts private writing in the logs.
Rails.application.config.filter_parameters += ['document.body']
