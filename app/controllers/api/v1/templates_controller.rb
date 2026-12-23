module Api
  module V1
    # Resetting a page type's template to the defaults, as the template editor's "Reset template"
    # button does on the website (TemplateResetService). The reset deletes the template's
    # categories and fields (values on them go with them) and recreates the built-in ones, so the
    # mobile app can't do it through sync: the changes reach devices in the next pull.
    #
    #   GET  /api/v1/templates/:content_type/reset   what a reset would change (for the confirmation)
    #   POST /api/v1/templates/:content_type/reset   reset it (the official app only)
    class TemplatesController < ApiController
      before_action :require_first_party!, only: [:reset]
      before_action :set_content_class

      def reset_impact
        render json: TemplateResetService.new(@current_api_user, @content_class.name).analyze_reset_impact
      end

      def reset
        result = TemplateResetService.new(@current_api_user, @content_class.name).reset_template!
        return render_api_error(:unprocessable_entity, 'reset_failed', "Couldn't reset the template. Try again in a minute.") unless result[:success]

        render json: result.slice(:success, :message, :deleted_categories, :deleted_fields, :created_categories, :created_fields)
      end

      private

      def set_content_class
        @content_class = PageWriter.content_class(params[:content_type])
        render_api_error(:not_found, 'unknown_content_type', "Unknown content type \"#{params[:content_type]}\". See /api/v1/content_types.") unless @content_class
      end

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can reset templates.')
      end
    end
  end
end
