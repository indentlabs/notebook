module Api
  module V1
    module Community
      # Public profiles, as on the website's /@username pages (docs/community_api.md, "Profiles").
      #
      #   GET    /api/v1/community/users/:id                 a profile (:id is a user id or a username)
      #   GET    /api/v1/community/users/:id/pages           ?type=Character&page=  their public pages, 20 a page
      #   GET    /api/v1/community/users/:id/activity        their public shares and forum posts, newest first
      #   GET    /api/v1/community/users/:id/followers       ?page=  100 a page
      #   GET    /api/v1/community/users/:id/following       ?page=
      #   GET    /api/v1/community/users/:id/tags/:slug      their public pages with a tag
      #   POST   /api/v1/community/users/:id/follow          follow their public updates
      #   DELETE /api/v1/community/users/:id/follow
      #   POST   /api/v1/community/users/:id/block           (also unfollows both ways, as on the website)
      #   DELETE /api/v1/community/users/:id/block
      #   GET    /api/v1/community/pages/:type/:id           a public page, readable signed out
      class UsersController < BaseController
        PAGES_PER_PAGE  = 20
        PEOPLE_PER_PAGE = 100
        PAGE_TYPES      = (Rails.application.config.content_types[:all].map(&:name) + %w[Timeline]).freeze

        before_action :require_signed_in!, only: %i[follow unfollow block unblock]
        before_action :set_user, except: %i[page]

        def show
          content = public_content
          render json: {
            user:               presenter.profile(@user),
            page_counts:        content.transform_values(&:count).select { |_type, count| count.positive? },
            popular_tags:       popular_tags,
            featured_universes: @user.universes.is_public.order(updated_at: :desc).limit(3).map { |universe| presenter.page(universe) },
            favorite_pages:     favorite_pages.map { |page| presenter.page(page) },
            collections:        @user.page_collections.where(privacy: 'public').order(updated_at: :desc).map { |collection| presenter.collection(collection) },
            published_in:       @user.published_in_page_collections.where(privacy: 'public').limit(20).map { |collection| presenter.collection(collection) },
            total_public_pages: content.values.sum(&:count)
          }
        end

        def pages
          type = params[:type].to_s
          return render_api_error(:unprocessable_entity, 'invalid', "type must be one of: #{PAGE_TYPES.join(', ')}.") unless PAGE_TYPES.include?(type)

          relation = public_relation(type).order(:name, :id)
          rows     = relation.offset((page_param - 1) * PAGES_PER_PAGE).limit(PAGES_PER_PAGE + 1).to_a
          render json: {
            pages:    rows.first(PAGES_PER_PAGE).map { |page| presenter.page(page) },
            page:     page_param,
            has_more: rows.size > PAGES_PER_PAGE
          }
        end

        def activity
          shares = ContentPageShare.where(user_id: @user.id, privacy: 'public')
                                   .includes(:content_page, :secondary_content_page, share_comments: :user)
                                   .order(created_at: :desc).limit(20).to_a
          posts = Thredded::Post.includes(:postable).where(user_id: @user.id, moderation_state: 'approved')
                                .order(created_at: :desc).limit(10).to_a

          items  = shares.map { |share| { type: 'share', created_at: share.created_at, share: presenter.share(share, comments: false) } }
          items += posts.filter_map { |post| forum_post_item(post) }
          render json: { activity: items.sort_by { |item| item[:created_at] }.reverse.first(20).map { |item| item.merge(created_at: item[:created_at]&.iso8601(3)) } }
        end

        def followers
          people(@user.followed_by_users)
        end

        def following
          people(@user.followed_users)
        end

        def tag
          slug   = params[:slug].to_s.downcase
          groups = (PAGE_TYPES + %w[Document]).filter_map do |type|
            ids = PageTag.where(user_id: @user.id, page_type: type, slug: slug).pluck(:page_id)
            next if ids.empty?

            klass = type.constantize
            pages = klass.where(id: ids, user_id: @user.id, privacy: 'public').order(klass == Document ? :title : :name).to_a
            { type: type, pages: pages.map { |page| presenter.page(page) } } if pages.any?
          end
          tag = PageTag.where(user_id: @user.id, slug: slug).pick(:tag)
          return render_api_error(:not_found, 'not_found', 'That tag does not exist.') if tag.nil?

          render json: { tag: tag, slug: slug, groups: groups }
        end

        def follow
          return render_api_error(:unprocessable_entity, 'own_account', "You can't follow yourself.") if @user.id == @current_api_user.id
          return render_api_error(:forbidden, 'blocked', "You can't follow this person.") if @current_api_user.blocked_by?(@user)

          unless UserFollowing.exists?(user_id: @current_api_user.id, followed_user_id: @user.id)
            UserFollowing.create!(user_id: @current_api_user.id, followed_user_id: @user.id)
            @user.notifications.create(
              message_html:     "<div><span class='#{User.text_color}'>#{ERB::Util.h(@current_api_user.display_name)}</span> is now following your public updates.</div>",
              icon:             User.icon,
              icon_color:       User.color,
              happened_at:      DateTime.current,
              passthrough_link: Rails.application.routes.url_helpers.user_path(@current_api_user),
              reference_code:   'followed-by-user'
            )
          end
          render json: { user: presenter.profile(@user.reload) }
        end

        def unfollow
          UserFollowing.where(user_id: @current_api_user.id, followed_user_id: @user.id).find_each(&:destroy)
          render json: { user: presenter.profile(@user.reload) }
        end

        def block
          return render_api_error(:unprocessable_entity, 'own_account', "You can't block yourself.") if @user.id == @current_api_user.id

          UserBlocking.find_or_create_by!(user_id: @current_api_user.id, blocked_user_id: @user.id)
          render json: { user: presenter.profile(@user.reload) }
        end

        def unblock
          UserBlocking.where(user_id: @current_api_user.id, blocked_user_id: @user.id).destroy_all
          render json: { user: presenter.profile(@user.reload) }
        end

        # A public page in full (the same shape as GET /api/v1/pages/:type/:id), so the app can
        # open pages from profiles, the Stream and collections, signed out too
        def page
          klass = (PAGE_TYPES.include?(params[:type].to_s) && params[:type].to_s.constantize)
          return render_api_error(:not_found, 'unknown_content_type', "Unknown page type \"#{params[:type]}\".") unless klass

          record = Syncable.valid_uuid?(params[:id]) ? klass.find_by(uuid: params[:id].downcase) : klass.find_by(id: params[:id].to_i)
          return render_api_error(:not_found, 'not_found', 'Page not found') unless record && presenter.readable?(record)

          data = if klass == Timeline
            presenter.page(record).merge(events: record.timeline_events.order(:position).map { |event| timeline_event_json(event) })
          else
            ApiPagePresenter.full(record, ViewerCredential.new(@current_api_user))
          end
          render json: data.merge(owner: presenter.user(record.user), image_url: presenter.page(record)[:image_url])
        end

        private

        # Stands in for an API credential when naming linked pages for a reader: only pages they
        # can read get names
        ViewerCredential = Struct.new(:user) do
          def covers?(_record)
            true
          end
        end

        def set_user
          ref   = params[:id].to_s.delete_prefix('@')
          @user = ref.match?(/\A\d+\z/) ? User.find_by(id: ref.to_i) : User.where('LOWER(username) = ?', ref.downcase).first
          return render_api_error(:not_found, 'not_found', 'That user does not exist.') if @user.nil?
          return render_api_error(:not_found, 'profile_hidden', 'That user has chosen to hide their profile.') if @user.private_profile?

          blocked = @user.thredded_user_detail&.moderation_state == 'blocked'
          render_api_error(:not_found, 'profile_hidden', 'That user has had their profile hidden.') if blocked
        end

        def public_content
          @public_content ||= Rails.application.config.content_types[:all].each_with_object({}) do |klass, content|
            content[klass.name] = @user.send(klass.name.downcase.pluralize).is_public
          end.merge('Timeline' => @user.timelines.where(privacy: 'public'))
        end

        def public_relation(type)
          type == 'Timeline' ? @user.timelines.where(privacy: 'public') : @user.send(type.downcase.pluralize).is_public
        end

        def favorite_pages
          type = @user.favorite_page_type
          return [] unless Rails.application.config.content_types[:all].map(&:name).include?(type)

          @user.send(type.downcase.pluralize).is_public.order(updated_at: :desc).limit(12)
        end

        def popular_tags
          pairs = public_content.flat_map do |type, relation|
            PageTag.where(page_type: type, page_id: relation.select(:id)).pluck(:tag, :slug)
          end
          pairs.group_by(&:itself).map { |(tag, slug), uses| { tag: tag, slug: slug, count: uses.size } }
               .sort_by { |entry| [-entry[:count], entry[:tag].to_s] }.first(10)
        end

        def people(relation)
          rows = relation.where.not(id: blocked_ids).order(:id).offset((page_param - 1) * PEOPLE_PER_PAGE).limit(PEOPLE_PER_PAGE + 1).to_a
          render json: { users: rows.first(PEOPLE_PER_PAGE).map { |person| presenter.user(person) }, page: page_param, has_more: rows.size > PEOPLE_PER_PAGE }
        end

        def forum_post_item(post)
          topic = post.postable
          return nil if topic.nil? || topic.try(:moderation_state).to_s == 'blocked'

          {
            type:       'forum_post',
            created_at: post.created_at,
            forum_post: {
              id:          post.id,
              topic_id:    topic.id,
              topic_slug:  topic.try(:slug),
              topic_title: topic.title,
              excerpt:     presenter.excerpt(ForumPushJob.message_body(post), length: 200)
            }
          }
        end

        def timeline_event_json(event)
          {
            id:             event.id,
            title:          event.title,
            time_label:     event.time_label.presence,
            end_time_label: event.end_time_label.presence,
            description:    event.description.presence,
            event_type:     event.try(:event_type)
          }
        end
      end
    end
  end
end
