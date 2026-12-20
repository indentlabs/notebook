module Webhooks
  # RevenueCat webhook (purchases, renewals, cancellations, expirations in the mobile app). We
  # check the Authorization header set on the webhook, then refresh each Notebook.ai user the
  # event names from RevenueCat's API (RevenueCatService.sync), which is idempotent, so retries
  # and duplicate events are harmless. Anything other than 200 makes RevenueCat retry.
  class RevenueCatController < ActionController::API
    def create
      expected = ENV['REVENUECAT_WEBHOOK_AUTH'].to_s
      given    = request.headers['Authorization'].to_s
      unless expected.present? && ActiveSupport::SecurityUtils.secure_compare(given, expected)
        return head :unauthorized
      end

      event = params.to_unsafe_h.fetch('event', {})
      RevenueCatService.users_for_event(event).each do |user|
        RevenueCatService.sync(user)
      end

      head :ok
    rescue RevenueCatService::ApiFailure, RevenueCatService::NotConfigured, Net::OpenTimeout, Net::ReadTimeout => e
      Rails.logger.warn("RevenueCat webhook: #{e.class}: #{e.message}")
      head :service_unavailable
    end
  end
end
