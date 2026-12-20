module Api
  module V1
    # Premium for the mobile app: what the account has, and redeeming Premium codes, the same as
    # the website's billing page (SubscriptionsController#redeem_code).
    #
    #   GET  /api/v1/premium          the account's Premium: plan, active codes, when they end
    #   POST /api/v1/premium/redeem   {code}  redeem a Premium code
    #
    # Buying a subscription still happens on the website.
    class PremiumController < ApiController
      before_action :require_first_party!, only: [:redeem]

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

      private

      def premium_status
        user = @current_api_user
        plan = BillingPlan.find_by(id: user.selected_billing_plan_id) if BillingPlan::PREMIUM_IDS.include?(user.selected_billing_plan_id)
        promotions = user.promotions.active.order(:expires_at).to_a

        {
          premium: user.on_premium_plan?,
          # "subscription" (paid on the website), "code" (a Premium code), or null
          source:  plan ? 'subscription' : (promotions.any? ? 'code' : nil),
          plan:    plan && { name: plan.name, monthly_cents: plan.monthly_cents },
          codes:   promotions.group_by(&:page_unlock_promo_code_id).map do |_code_id, rows|
            {
              content_types: rows.map(&:content_type).sort,
              expires_at:    rows.map(&:expires_at).max&.iso8601
            }
          end,
          premium_until: plan ? nil : promotions.map(&:expires_at).max&.iso8601
        }
      end

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can redeem Premium codes.')
      end
    end
  end
end
