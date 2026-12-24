# The app ran on Rails 5.0's framework defaults until December 2026, when
# config.load_defaults moved to 6.1 as a step towards Rails 7. The settings
# below are held at the values the app ran with before, because switching them
# changes something users or other systems can notice. Switch them one per pull
# request, each checked on its own, and delete a line once its new value ships.
#
# Rails 6.1 defaults that were switched on with the load_defaults change (no
# visible effect): mail jobs use ActionMailer::MailDeliveryJob; Active Job
# retries add jitter and skip after_* callbacks when a before_* callback aborts;
# the single-database connection handler; Active Storage tracks variants in
# active_storage_variant_records and uses the default queue; HTTP to HTTPS
# redirects use 308; TimeWithZone#localtime keeps its UTC offset. (Active
# Storage cuts each variant of an avatar or header image once more, the first
# time it's shown, to record it.) form_with stays non-Ajax: 5.0's setting
# loaded as nil, which already behaved like 6.1's false.

# Loaded from config/application.rb right after load_defaults. As an
# initializer it would run too late: Active Record and Action Controller have
# already copied some of these settings by then.
module Notebook
  class Application
    # --- Cookies and sessions -------------------------------------------------
    # Each of these changes how cookies are written. Code without the setting
    # can't read cookies written with it, so rolling back after switching one
    # signs everyone out. Switch them only once rolling back is unlikely.

    # New: AES-256-GCM encrypted cookies (old ones are still read and upgraded).
    config.action_dispatch.use_authenticated_cookie_encryption = false
    # New: cookies carry their purpose and expiry inside the signed value.
    config.action_dispatch.use_cookies_with_metadata = false
    # New: AES-256-GCM for ActiveSupport::MessageEncryptor by default.
    config.active_support.use_authenticated_message_encryption = false
    # New: SameSite=Lax on every cookie. Can break cross-site POST returns
    # (payment providers, OAuth form_post); check those flows first.
    config.action_dispatch.cookies_same_site_protection = nil

    # --- Forms and CSRF -------------------------------------------------------

    # New: form_with fields get id attributes (changes page HTML).
    config.action_view.form_with_generates_ids = false
    # New: forms stop including the hidden utf8=✓ field (changes page HTML).
    config.action_view.default_enforce_utf8 = true
    # New: CSRF protection on ActionController::Base itself, which would also
    # cover Devise and Doorkeeper controllers that skip ApplicationController.
    config.action_controller.default_protect_from_forgery = false
    # URL-safe CSRF tokens are on (6.1 default; Rails 7.1 removes the option).
    # Tokens on pages rendered before the switch still verify: URL-safe
    # decoding accepts the old + and / characters too.

    # --- Caching --------------------------------------------------------------
    # Each of these changes cache keys or ETags, which empties the cache once.

    # Rails 7.1 deprecates 6.1's cache entry format (7.2 removes it). The 7.0
    # format reads entries written in the old one, so the cache stays warm.
    config.active_support.cache_format_version = 7.0

    config.active_record.cache_versioning = false
    config.active_record.collection_cache_versioning = false
    config.active_support.hash_digest_class = ::Digest::MD5

    # --- Other ----------------------------------------------------------------

    # New: setting one side of a has_many also sets the inverse belongs_to,
    # which can change what callbacks and validations see.
    config.active_record.has_many_inversing = false
    # New: Link preload headers for every script and stylesheet tag.
    config.action_view.preload_links_header = false
    # New: a missing asset raises instead of rendering a path to it.
    config.assets.unknown_asset_fallback = true
    # New (nil): mail jobs on the default queue. Keep the mailers queue.
    config.action_mailer.deliver_later_queue_name = :mailers
    # Rails 8.1 makes this the only behaviour: Time#to_time and
    # DateTime#to_time keep the receiver's time zone, not just its offset.
    # Only Date#to_time and String#to_time are called in the app, which this
    # doesn't touch.
    config.active_support.to_time_preserves_timezone = :zone
  end
end
