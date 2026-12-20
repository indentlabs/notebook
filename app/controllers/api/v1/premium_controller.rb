module Api
  module V1
    # Premium for the mobile app: what the account has, and redeeming Premium codes, the same as
    # the website's billing page (SubscriptionsController#redeem_code).
    #
    #   GET  /api/v1/premium          the account's Premium: plan, active codes, when they end
    #   POST /api/v1/premium/redeem   {code}  redeem a Premium code
    #   POST /api/v1/premium/refresh  ask RevenueCat about the account's Google Play subscription
    #
    # Subscriptions are bought on the website (Stripe) or in the app (Google Play, through
    # RevenueCat, which identifies people by their user id; see RevenueCatService).
    class PremiumController < ApiController
      before_action :require_first_party!, only: [:redeem, :refresh]

      def show
        render json: premium_status
      end

      def redeem
        result = PremiumCodeService.redeem(@current_api_user, params[:code])
        return render_api_error(:unprocessable_entity, result.error.to_s, result.message) unless result.ok?

        @current_api_user.reload
        render json: premium_status.merge(redeemed: {
          content_types: result.code.page_types,
          days:          result.code.days_active
        })
      end

      # After a purchase or restore in the app: RevenueCat's webhook may not have arrived yet.
      def refresh
        unless RevenueCatService.configured?
          return render_api_error(:service_unavailable, 'store_not_configured', "This server isn't set up for app store purchases yet.")
        end

        RevenueCatService.sync(@current_api_user)
        @current_api_user.reload
        render json: premium_status
      rescue RevenueCatService::ApiFailure, Net::OpenTimeout, Net::ReadTimeout
        render_api_error(:bad_gateway, 'store_unreachable', "Couldn't check your purchase with the store. Try again in a minute.")
      end

      private

      def premium_status
        user = @current_api_user
        plan = BillingPlan.find_by(id: user.selected_billing_plan_id) if BillingPlan::PREMIUM_IDS.include?(user.selected_billing_plan_id)
        promotions = user.promotions.active.order(:expires_at).to_a
        store = user.store_subscriptions.active.first

        {
          premium: user.on_premium_plan?,
          # "subscription" (paid on the website), "store" (Google Play / App Store), "code" (a
          # Premium code), or null
          source:  plan ? 'subscription' : (store ? 'store' : (promotions.any? ? 'code' : nil)),
          plan:    plan && { name: plan.name, monthly_cents: plan.monthly_cents },
          store:   store && {
            store:          store.store,
            product_id:     store.product_id,
            expires_at:     store.expires_at&.iso8601,
            will_renew:     store.will_renew,
            billing_issue:  store.billing_issue,
            management_url: store.management_url
          },
          codes:   promotions.group_by(&:page_unlock_promo_code_id).map do |_code_id, rows|
            {
              content_types: rows.map(&:content_type).sort,
              expires_at:    rows.map(&:expires_at).max&.iso8601
            }
          end,
          premium_until: plan || store ? nil : promotions.map(&:expires_at).max&.iso8601
        }
      end

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can redeem Premium codes.')
      end
    end
  end
end
