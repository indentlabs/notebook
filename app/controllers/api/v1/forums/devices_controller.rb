module Api
  module V1
    module Forums
      # Phones that get push notifications (docs/forum_api.md, "Notifications").
      #
      #   POST   /api/v1/forum/devices   register {token, platform}
      #   DELETE /api/v1/forum/devices   forget a phone {token} (on sign-out)
      class DevicesController < BaseController
        before_action :require_signed_in!

        def create
          device = PushDevice.register!(user: @current_api_user, token: params[:token].to_s, platform: params[:platform].to_s.presence)
          render json: { registered: true, platform: device.platform }, status: :created
        rescue ActiveRecord::RecordInvalid => e
          validation_error(e.record)
        end

        def destroy
          PushDevice.where(user_id: @current_api_user.id, token: params[:token].to_s).delete_all
          render json: { registered: false }
        end
      end
    end
  end
end
