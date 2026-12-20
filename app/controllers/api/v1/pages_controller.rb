module Api
  module V1
    # Read and write worldbuilding pages (characters, locations, universes, ...).
    #
    #   GET    /api/v1/me
    #   PATCH  /api/v1/me                   { time_zone: "America/Denver", enabled_page_types: [...] }  (the official app only)
    #   GET    /api/v1/content_types
    #   GET    /api/v1/schema/:content_type
    #   GET    /api/v1/pages/:content_type          ?universe_id=&q=&page=&per_page=
    #   GET    /api/v1/pages/:content_type/:id      ?include_blank_fields=true
    #   POST   /api/v1/pages/:content_type          { name, universe_id, fields: { "Label" => value } }
    #   PATCH  /api/v1/pages/:content_type/:id      { name, fields: { "Label" => value } }
    #   DELETE /api/v1/pages/:content_type/:id   (the site and the official app only: tokens can't delete)
    #
    # Tokens only see and change pages in the universes they were given (see UniverseScope).
    # Field values are strings, except link fields (a list of page codes like "Location-4")
    # and tag fields (a list of tags).
    class PagesController < ApiController
      MAX_PER_PAGE = 100

      before_action :set_content_class, except: [:me, :update_me, :content_types]
      before_action :set_page, only: [:show, :update, :destroy]

      rescue_from PageWriter::Forbidden,    with: ->(e) { render_api_error(:forbidden, 'forbidden', e.message) }
      rescue_from PageWriter::InvalidField, with: ->(e) { render_api_error(:unprocessable_entity, 'invalid_field', e.message) }
      rescue_from ActiveRecord::RecordInvalid, with: ->(e) { render_api_error(:unprocessable_entity, 'invalid', e.record.errors.full_messages.to_sentence) }

      def me
        render json: {
          id:            @current_api_user.id,
          name:          @current_api_user.display_name,
          username:      @current_api_user.username,
          premium:       @current_api_user.on_premium_plan?,
          # Making anything public needs a confirmed email address (RequiresConfirmedEmailToPublish)
          can_publish:   @current_api_user.can_publish?,
          content_types: content_type_summaries,
          token_scopes:  @credential.scopes,
          universes:     @credential.universe_scope.describe,
          upload_space:  upload_space,
          # The day words count towards (IANA name), and whether the person picked it on the website
          # (if not, the app keeps it in step with the phone's zone through PATCH /me)
          time_zone:        TimeZoneResolver.iana_for(@current_api_user.time_zone.presence || 'UTC') || 'Etc/UTC',
          time_zone_chosen: @current_api_user.time_zone_chosen?
        }
      end

      # The app sends the phone's time zone. Like the website's automatic time zone, it only changes
      # an account still on the UTC default, never a zone the person picked.
      def update_me
        unless @credential.session? || @credential.first_party?
          return render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can change account settings.')
        end

        if params.key?(:enabled_page_types)
          error = update_enabled_page_types(params[:enabled_page_types])
          return render_api_error(:unprocessable_entity, 'invalid', error) if error
        end

        if params.key?(:time_zone)
          zone = TimeZoneResolver.rails_name_for(params[:time_zone])
          return render_api_error(:unprocessable_entity, 'invalid', 'time_zone must be an IANA time zone, like "America/Denver".') if zone.nil?

          user = @current_api_user
          user.update!(time_zone: zone) if !user.time_zone_chosen? && user.time_zone.to_s.in?(['', 'UTC'])
        end

        me
      end

      def content_types
        render json: { data: content_type_summaries }
      end

      def schema
        categories = @content_class.attribute_categories(@current_api_user).to_a
        fields     = AttributeField.where(attribute_category_id: categories.map(&:id), hidden: [false, nil]).order(:position, :id).group_by(&:attribute_category_id)

        render json: {
          type: @content_class.name,
          categories: categories.map { |category|
            {
              id:     category.id,
              label:  category.label,
              fields: Array(fields[category.id]).map { |field| { id: field.id, label: field.label, type: field.field_type } }
            }
          }
        }
      end

      def index
        scope = readable_scope
        scope = scope.where(universe_id: params[:universe_id].to_i) if params[:universe_id].present? && @content_class != Universe
        scope = scope.where('LOWER(name) LIKE ?', "%#{ActiveRecord::Base.sanitize_sql_like(params[:q].to_s.downcase)}%") if params[:q].present?

        per_page = params.fetch(:per_page, 50).to_i.clamp(1, MAX_PER_PAGE)
        page     = [params.fetch(:page, 1).to_i, 1].max
        total    = scope.count
        pages    = scope.order(updated_at: :desc, id: :desc).offset((page - 1) * per_page).limit(per_page)
        pages    = pages.includes(:universe) if @content_class != Universe

        render json: {
          data: pages.map { |content| summary_for(content) },
          meta: { page: page, per_page: per_page, total: total }
        }
      end

      def show
        render json: page_json(@page)
      end

      def create
        content = PageWriter.create!(
          content_class: @content_class,
          user:          @current_api_user,
          name:          params[:name],
          universe_id:   params[:universe_id],
          fields:        fields_param,
          scope:         @credential.universe_scope
        )
        @updates_used_this_request += 1
        @credential.grant_universe!(content) if content.is_a?(Universe)
        ApiActivity.record!(@credential, :create_page, content)

        render json: page_json(content), status: :created
      end

      def update
        raise PageWriter::Forbidden, "You don't have permission to edit that." unless @page.updatable_by?(@current_api_user)

        writer = PageWriter.new(@page, user: @current_api_user, scope: @credential.universe_scope)
        values = fields_param
        values[writer.name_field.id] = params[:name] if params[:name].present? && writer.name_field
        values[writer.universe_field.id] = params[:universe_id] if params.key?(:universe_id) && writer.universe_field
        writer.write!(values)
        @updates_used_this_request += values.size
        ApiActivity.record!(@credential, :update_page, @page)

        render json: page_json(@page.reload)
      end

      def destroy
        raise PageWriter::Forbidden, 'Pages can only be deleted on the website or in the Notebook.ai app.' unless @credential.can_delete?
        raise PageWriter::Forbidden, "Only the page's owner can delete it." unless @current_api_user.can_delete?(@page)

        @page.destroy
        @updates_used_this_request += 1
        ApiActivity.record!(@credential, :delete_page, @page) unless @credential.session?

        render json: { deleted: true, id: @page.id, type: @content_class.name }
      end

      private

      # Gallery upload space, in kilobytes: what's left, what the user's images take up, and the
      # two together (which grows with Premium and referrals).
      def upload_space
        used = ImageUpload.where(user_id: @current_api_user.id).sum('(COALESCE(src_file_size, 0) + 999) / 1000').to_i
        remaining = [@current_api_user.upload_bandwidth_kb.to_i, 0].max
        { remaining_kb: remaining, used_kb: used, total_kb: remaining + used }
      end

      def set_content_class
        @content_class = PageWriter.content_class(params[:content_type])
        render_api_error(:not_found, 'unknown_content_type', "Unknown content type \"#{params[:content_type]}\". See /api/v1/content_types.") unless @content_class
      end

      def set_page
        # Pages can be looked up by integer id or by uuid
        @page = Syncable.valid_uuid?(params[:id]) ? @content_class.find_by(uuid: params[:id].downcase) : @content_class.find_by(id: params[:id].to_i)
        render_api_error(:not_found, 'not_found', 'Page not found') unless @page&.readable_by?(@current_api_user) && @credential.covers?(@page)
      end

      def readable_scope
        ApiPagePresenter.readable_scope(@content_class, @credential)
      end

      def fields_param
        raw = params[:fields]
        return {} if raw.blank?

        raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
      end

      def summary_for(content)
        ApiPagePresenter.summary(content)
      end

      def page_json(content)
        ApiPagePresenter.full(content, @credential, include_blank_fields: params[:include_blank_fields].to_s == 'true')
      end

      # `enabled`: the page types switched on in the person's notebook (the website's "Customize
      # your notebook pages"), which decides what shows in their navigation
      def content_type_summaries
        always_on = Rails.application.config.content_types[:always_on].map(&:name)
        activated = @current_api_user.user_content_type_activators.pluck(:content_type)
        Rails.application.config.content_types[:all].map do |klass|
          {
            type:       klass.name,
            can_create: @current_api_user.can_create?(klass),
            enabled:    always_on.include?(klass.name) || activated.include?(klass.name)
          }
        end
      end

      # PATCH /me { enabled_page_types: ["Character", "Location", ...] } sets which page types are
      # switched on, as toggling them on the website's customization page does. Types not listed
      # are switched off; Universe is always on.
      def update_enabled_page_types(types)
        always_on  = Rails.application.config.content_types[:always_on].map(&:name)
        toggleable = Rails.application.config.content_types[:all].map(&:name) - always_on
        wanted     = Array(types).map(&:to_s).uniq - always_on
        unknown    = wanted - toggleable
        return "Unknown page types: #{unknown.join(', ')}." if unknown.any?

        activators = @current_api_user.user_content_type_activators
        current    = activators.pluck(:content_type)
        UserContentTypeActivator.transaction do
          activators.where(content_type: current - wanted).destroy_all
          (wanted - current).each { |type| activators.create!(content_type: type) }
        end
        nil
      end
    end
  end
end
