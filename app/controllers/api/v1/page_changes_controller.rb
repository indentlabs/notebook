module Api
  module V1
    # A page's changelog for the mobile app: the same changes, stats and order as the website's
    # changelog page (ContentController#changelog), as JSON.
    #
    #   GET /api/v1/pages/:content_type/:id/changes?page=1     :id is the page's uuid or integer id
    #
    # Like the website, only people who can edit the page see its changelog.
    class PageChangesController < ApiController
      PER_PAGE = 50

      before_action :set_page

      def index
        events = ContentChangeEvent.where(
          content_id:   Attribute.where(entity_type: @page.class.name, entity_id: @page.id),
          content_type: 'Attribute'
        ).or(ContentChangeEvent.where(
          content_id:   @page.id,
          content_type: @page.class.name,
          action:       ContentChangeEvent::IMAGE_ACTIONS
        )).includes(:user).order(created_at: :desc, id: :desc).paginate(page: params[:page], per_page: PER_PAGE)

        list = events.to_a
        render json: {
          page:          page_summary,
          stats:         (stats_json if events.current_page == 1),
          changes:       serialize_events(list),
          current_page:  events.current_page,
          total_pages:   events.total_pages,
          total_entries: events.total_entries
        }
      end

      private

      def set_page
        klass = PageWriter.content_class(params[:content_type])
        return render_api_error(:not_found, 'unknown_content_type', "Unknown content type \"#{params[:content_type]}\".") unless klass

        @page = Syncable.valid_uuid?(params[:id]) ? klass.find_by(uuid: params[:id].downcase) : klass.find_by(id: params[:id].to_i)
        return if @page&.updatable_by?(@current_api_user) && @credential.covers?(@page)

        render_api_error(:not_found, 'not_found', 'Page not found')
      end

      def page_summary
        {
          uuid:       @page.uuid,
          id:         @page.id,
          type:       @page.class.name,
          created_at: @page.created_at&.iso8601(3),
          created_by: user_json(@page.user)
        }
      end

      def stats_json
        stats   = ChangelogStatsService.new(@page)
        biggest = stats.biggest_single_update
        streak  = stats.longest_writing_streak
        {
          total_changes:        stats.total_changes,
          active_days:          stats.active_days,
          biggest_edit_session: biggest ? biggest[:field_count] : 0,
          days_since_creation:  stats.days_since_creation,
          weeks:                stats.change_intensity_by_week.map { |week| { week_start: week[:week_start].to_date.iso8601, change_count: week[:change_count] } },
          longest_streak:       streak && { length: streak[:length], start_date: streak[:start_date].iso8601, end_date: streak[:end_date].iso8601 }
        }
      end

      def serialize_events(events)
        attribute_ids = events.reject(&:image_event?).map(&:content_id)
        attributes    = Attribute.with_deleted.where(id: attribute_ids).index_by(&:id)
        fields        = AttributeField.with_deleted.where(id: attributes.values.map(&:attribute_field_id)).includes(:attribute_category).index_by(&:id)
        field_uuids   = SyncBackfill.uuids_for(AttributeField, fields.keys)

        events.filter_map do |event|
          # Like the website, changes nobody is credited with (old data) aren't listed
          next if event.user.nil?

          base = {
            id:           event.id,
            action:       event.action,
            created_at:   event.created_at.iso8601(3),
            change_count: event.change_count,
            user:         user_json(event.user)
          }

          if event.image_event?
            base.merge(kind: 'image', image: image_json(event))
          else
            attribute = attributes[event.content_id]
            field     = attribute && fields[attribute.attribute_field_id]
            next if field.nil?

            change = field_change(event, field, field_uuids[field.id])
            next if change.nil?

            base.merge(kind: 'field', field: change)
          end
        end
      end

      # The one field an attribute event changed, with the website's placeholders for blank and
      # private values. Nil when nothing visible changed.
      def field_change(event, field, field_uuid)
        old_value, new_value = Array(event.changed_fields['value'])
        return nil if old_value == new_value || (old_value.blank? && new_value.blank?)

        hidden = field.label.to_s.start_with?('Private') && !sees_private_fields?
        category = field.attribute_category
        {
          uuid:           field_uuid,
          label:          field.label,
          field_type:     field.field_type,
          category_label: category&.label,
          category_icon:  category&.icon,
          hidden:         hidden,
          old_value:      hidden ? ContentChangeEvent::PRIVATE_PLACEHOLDER : old_value.to_s,
          new_value:      hidden ? ContentChangeEvent::PRIVATE_PLACEHOLDER : new_value.to_s
        }
      end

      # Fields labeled "Private ..." are only shown to the page's universe owner (or the page's
      # owner when it's in no universe), as on the website
      def sees_private_fields?
        return @sees_private_fields if defined?(@sees_private_fields)

        @sees_private_fields = if @page.is_a?(Universe)
          @page.user_id == @current_api_user.id
        elsif @page.respond_to?(:universe) && @page.universe
          @page.universe.user_id == @current_api_user.id
        else
          @page.user_id == @current_api_user.id
        end
      end

      def image_json(event)
        snapshot = event.image_snapshot
        record   = event.image_record
        image    = record && ContentImage.wrap(record)
        {
          uuid:      record.try(:uuid),
          type:      snapshot['type'],
          privacy:   snapshot['privacy'],
          thumb_url: image && SyncImages.absolute(image.url(:thumb)),
          changes:   event.field_changes
        }
      end

      def user_json(user)
        return nil if user.nil?

        avatar = (SyncImages.absolute(Rails.application.routes.url_helpers.rails_blob_path(user.avatar, only_path: true)) if user.avatar.attached?)
        { id: user.id, name: user.display_name, avatar_url: avatar }
      rescue StandardError
        { id: user.id, name: user.display_name, avatar_url: nil }
      end
    end
  end
end
