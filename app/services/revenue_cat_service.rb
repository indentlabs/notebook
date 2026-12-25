require 'net/http'

# Premium bought in the mobile app through Google Play (and later the App Store), via RevenueCat.
# The app identifies people to RevenueCat by their Notebook.ai user id. After a purchase (the
# app calls POST /api/v1/premium/refresh) and on every RevenueCat webhook, we ask RevenueCat's
# API for the person's current entitlement and store it as a StoreSubscription, rather than
# acting on each event type (RevenueCat's recommendation). See docs/mobile_sync.md, "Premium".
#
# Settings (environment):
#   REVENUECAT_SECRET_KEY     secret API key (sk_...) for GET /v1/subscribers
#   REVENUECAT_WEBHOOK_AUTH   the Authorization header value set on the RevenueCat webhook
#   REVENUECAT_ENTITLEMENT    entitlement that means Premium (default "premium")
#   REVENUECAT_ALLOW_SANDBOX  "1" to let test purchases (license testers) turn on Premium;
#                             off by default, so test buys never grant Premium on the live site
class RevenueCatService < Service
  API_BASE = 'https://api.revenuecat.com/v1'.freeze
  PREMIUM_BANDWIDTH_KB = 10_000_000
  REFERRAL_BONUS_KB    = 100_000

  class NotConfigured < StandardError; end
  class ApiFailure < StandardError; end

  def self.configured?
    ENV['REVENUECAT_SECRET_KEY'].present?
  end

  def self.entitlement
    ENV.fetch('REVENUECAT_ENTITLEMENT', 'premium')
  end

  def self.allow_sandbox?
    ENV['REVENUECAT_ALLOW_SANDBOX'] == '1'
  end

  # Fetches the person's RevenueCat customer and applies it. Returns their StoreSubscription
  # (nil when they have none).
  def self.sync(user)
    apply(user, fetch_subscriber(user.id))
  end

  def self.fetch_subscriber(app_user_id)
    raise NotConfigured, 'REVENUECAT_SECRET_KEY is not set' unless configured?

    uri = URI("#{API_BASE}/subscribers/#{ERB::Util.url_encode(app_user_id.to_s)}")
    request = Net::HTTP::Get.new(uri)
    request['Authorization'] = "Bearer #{ENV['REVENUECAT_SECRET_KEY']}"
    request['Accept'] = 'application/json'

    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) do |http|
      http.request(request)
    end
    raise ApiFailure, "RevenueCat answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  end

  # Applies a RevenueCat customer (the GET /v1/subscribers answer) to the user: stores the
  # Premium entitlement, or removes it when it's gone, and adjusts upload space when Premium
  # starts or the end of it is due.
  def self.apply(user, payload)
    subscriber = payload.fetch('subscriber', {})
    granted    = subscriber.dig('entitlements', entitlement)
    product    = granted && subscriber.dig('subscriptions', granted['product_identifier'].to_s)
    sandbox    = product ? product['is_sandbox'] == true : false
    granted    = nil if granted && sandbox && !allow_sandbox?

    was_premium = user.on_premium_plan?
    row = user.store_subscriptions.find_or_initialize_by(entitlement: entitlement)

    if granted.nil?
      row.destroy if row.persisted?
      user.store_subscriptions.reset
      schedule_downgrade(user, Time.current) if was_premium && !user.reload.on_premium_plan?
      return nil
    end

    row.assign_attributes(
      store:                   product&.dig('store'),
      product_id:              granted['product_identifier'],
      purchased_at:            parse_time(granted['purchase_date']),
      expires_at:              parse_time(granted['expires_date']),
      grace_period_expires_at: parse_time(granted['grace_period_expires_date']),
      will_renew:              product ? product['unsubscribe_detected_at'].nil? : true,
      billing_issue:           product ? product['billing_issues_detected_at'].present? : false,
      sandbox:                 sandbox,
      management_url:          subscriber['management_url'],
      synced_at:               Time.current
    )
    row.save!
    user.store_subscriptions.reset

    if row.active?
      grant_premium_space(user) unless was_premium
      notify_started(user) unless was_premium
      schedule_downgrade(user, row.ends_at) if row.ends_at
    elsif was_premium && !user.reload.on_premium_plan?
      schedule_downgrade(user, Time.current)
    end

    row
  end

  # The Notebook.ai users a webhook event is about: its app user id, the original one, aliases,
  # and both sides of a transfer. Only numeric ids are ours (anonymous ids start with $RCAnonymousID).
  def self.users_for_event(event)
    ids = [event['app_user_id'], event['original_app_user_id'], *Array(event['aliases']),
           *Array(event['transferred_from']), *Array(event['transferred_to'])]
    numeric = ids.compact.map(&:to_s).grep(/\A\d+\z/).uniq
    User.where(id: numeric).to_a
  end

  def self.parse_time(value)
    value.present? ? Time.zone.parse(value.to_s) : nil
  end

  # Same allowance as a Premium code (PremiumCodeService) or plan: about 10 GB plus referral
  # bonuses, minus what's uploaded.
  def self.grant_premium_space(user)
    remaining = PREMIUM_BANDWIDTH_KB \
      - user.image_uploads.sum(:src_file_size) / 1000 \
      + user.referrals.count * REFERRAL_BONUS_KB
    user.update(upload_bandwidth_kb: remaining) if remaining > user.upload_bandwidth_kb.to_i
  end

  # PremiumDowngradeJob puts upload space back to free once nothing gives Premium any more.
  def self.schedule_downgrade(user, at)
    PremiumDowngradeJob.set(wait_until: at + 1.minute).perform_later(user.id)
  end

  def self.notify_started(user)
    user.notifications.create(
      message_html:     "<div class='yellow-text text-darken-4'>You signed up for Premium!</div><div>Click here to turn on your Premium pages.</div>",
      icon:             'star',
      icon_color:       'text-darken-3 yellow',
      happened_at:      DateTime.current,
      passthrough_link: Rails.application.routes.url_helpers.customization_content_types_path,
      reference_code:   'premium-activation'
    )
  end
end
