module Api
  module V1
    module Forums
      # Topics and their posts (docs/forum_api.md, "Topics").
      #
      #   GET    /api/v1/forum/boards/:board_id/topics   a board's topics (?page, ?category_id)
      #   POST   /api/v1/forum/boards/:board_id/topics   start a topic {title, content, category_ids}
      #   GET    /api/v1/forum/topics/unread             unread topics in every board (?page)
      #   GET    /api/v1/forum/topics/followed           topics this person follows (?page)
      #   GET    /api/v1/forum/search?q=                 search topics (?board_id, ?page)
      #   GET    /api/v1/forum/topics/:id                a topic and a page of its posts (?page = n, first_unread or last)
      #   PATCH  /api/v1/forum/topics/:id                rename, recategorize (moderators: lock, pin)
      #   DELETE /api/v1/forum/topics/:id                delete (its author or an admin)
      #   POST   /api/v1/forum/topics/:id/follow         follow / DELETE to unfollow
      #   POST   /api/v1/forum/topics/:id/read           mark read up to a post {post_id}
      #   POST   /api/v1/forum/topics/:id/save_to_document  save the topic as one of your documents
      class TopicsController < BaseController
        before_action :require_signed_in!, only: %i[unread followed create update destroy follow unfollow mark_read save_to_document]
        before_action :set_board, only: %i[index create]
        before_action :set_topic, only: %i[show update destroy follow unfollow mark_read save_to_document]
        before_action :require_can_post!, only: %i[create]

        def index
          scope = topics_scope.where(messageboard_id: @board.id)
          if params[:category_id].present?
            category = @board.categories.find(params[:category_id])
            scope = scope.joins(:topic_categories).where(thredded_topic_categories: { category_id: category.id }).unstuck
          else
            scope = scope.order_sticky_first
          end
          page = scope.order_recently_posted_first.kaminari_page(page_param).per(ForumApiPresenter::TOPICS_PER_PAGE)

          render json: {
            board:      presenter.board(@board),
            categories: @board.categories.order(:name).map { |c| presenter.category(c) },
            can_post:   signed_in? && Thredded::MessageboardPolicy.new(forum_user, @board).post?,
            topics:     topic_views(page).map { |view| presenter.topic(view) },
            pagination: presenter.pagination(page)
          }
        end

        def unread
          page = topics_scope.unread(forum_user).order_followed_first(forum_user).order_recently_posted_first
                             .kaminari_page(page_param).per(ForumApiPresenter::TOPICS_PER_PAGE)
          render json: { topics: topic_views(page).map { |view| presenter.topic(view) }, pagination: presenter.pagination(page) }
        end

        def followed
          page = topics_scope.followed_by(forum_user).order_recently_posted_first
                             .kaminari_page(page_param).per(ForumApiPresenter::TOPICS_PER_PAGE)
          render json: { topics: topic_views(page).map { |view| presenter.topic(view) }, pagination: presenter.pagination(page) }
        end

        def search
          query = params[:q].to_s.strip
          return render json: { query: query, topics: [], pagination: { page: 1, total_pages: 1, per_page: ForumApiPresenter::TOPICS_PER_PAGE } } if query.blank?

          scope = topics_scope
          scope = scope.where(messageboard_id: Thredded::Messageboard.friendly_find!(params[:board_id]).id) if params[:board_id].present?
          page = scope.search_query(query).order_recently_posted_first.kaminari_page(page_param).per(ForumApiPresenter::TOPICS_PER_PAGE)

          render json: { query: query, topics: topic_views(page).map { |view| presenter.topic(view) }, pagination: presenter.pagination(page) }
        end

        def show
          posts_scope = Thredded::PostPolicy::Scope.new(forum_user, @topic.posts).resolve.order_oldest_first
          total_pages = [(posts_scope.count.to_f / ForumApiPresenter::POSTS_PER_PAGE).ceil, 1].max
          view        = Thredded::TopicView.from_user(@topic, forum_user)
          page_number = requested_post_page(view, total_pages)

          page = posts_scope.includes(user: [{ avatar_attachment: :blob }, :promotions])
                            .kaminari_page(page_number).per(ForumApiPresenter::POSTS_PER_PAGE)
          posts = page.to_a

          if signed_in? && posts.any?
            Thredded::UserTopicReadState.touch!(forum_user.id, posts.last)
            view = Thredded::TopicView.from_user(@topic, forum_user) if params[:page].to_s == 'first_unread'
          end

          first_post_id = @topic.first_post&.id
          render json: {
            topic:      presenter.topic(view),
            posts:      posts.reject { |post| blocked_user_ids.include?(post.user_id) }.map { |post| presenter.post(post, first_post_id: first_post_id) },
            pagination: { page: page_number, total_pages: total_pages, per_page: ForumApiPresenter::POSTS_PER_PAGE }
          }
        end

        def create
          form = Thredded::TopicForm.new(
            title:        params[:title].to_s,
            content:      params[:content].to_s,
            category_ids: Array(params[:category_ids]).map(&:to_s),
            user:         @current_api_user,
            messageboard: @board
          )
          unless Thredded::TopicPolicy.new(@current_api_user, form.topic).create?
            return render_api_error(:forbidden, 'forbidden', "You can't start a topic in this board.")
          end

          form.post.source = 'mobile' if form.post.respond_to?(:source=) && @credential&.first_party?
          return validation_error(form) unless form.save

          topic = form.topic.reload
          render json: {
            topic:               presenter.topic(Thredded::TopicView.from_user(topic, @current_api_user)),
            post:                presenter.post(form.post.reload),
            held_for_moderation: form.post.pending_moderation?
          }, status: :created
        end

        def update
          policy = Thredded::TopicPolicy.new(@current_api_user, @topic)
          return render_api_error(:forbidden, 'forbidden', "You can't edit this topic.") unless policy.update?

          attributes = {}
          attributes[:title] = params[:title].to_s if params.key?(:title)
          if params.key?(:category_ids)
            ids = Array(params[:category_ids]).map(&:to_i)
            attributes[:category_ids] = @topic.messageboard.categories.where(id: ids).pluck(:id)
          end
          if policy.moderate?
            attributes[:locked] = ActiveModel::Type::Boolean.new.cast(params[:locked]) if params.key?(:locked)
            attributes[:sticky] = ActiveModel::Type::Boolean.new.cast(params[:sticky]) if params.key?(:sticky)
          end
          return validation_error(@topic) unless @topic.update(attributes)

          render json: { topic: presenter.topic(Thredded::TopicView.from_user(@topic.reload, @current_api_user)) }
        end

        def destroy
          return render_api_error(:forbidden, 'forbidden', "You can't delete this topic.") unless Thredded::TopicPolicy.new(@current_api_user, @topic).destroy?

          @topic.destroy!
          render json: { deleted: true }
        end

        def follow
          Thredded::UserTopicFollow.create_unless_exists(@current_api_user.id, @topic.id)
          render json: { followed: true }
        end

        def unfollow
          Thredded::UserTopicFollow.where(topic_id: @topic.id, user_id: @current_api_user.id).destroy_all
          render json: { followed: false }
        end

        def mark_read
          post = Thredded::PostPolicy::Scope.new(forum_user, @topic.posts).resolve.find(params[:post_id])
          Thredded::UserTopicReadState.touch!(@current_api_user.id, post)
          render json: { read: true }
        end

        def save_to_document
          document = ForumsProsifyService.save_to_document(@current_api_user, @topic)
          return render_api_error(:unprocessable_entity, 'invalid', "The topic couldn't be saved as a document.") unless document&.persisted?

          document.reload
          render json: { document: { id: document.id, uuid: document.try(:uuid), title: document.title } }, status: :created
        end

        private

        def topics_scope
          Thredded::TopicPolicy::Scope.new(forum_user, Thredded::Topic.all).resolve
                                      .where(messageboard_id: readable_board_ids)
        end

        def readable_board_ids
          Thredded::MessageboardPolicy::Scope.new(forum_user, Thredded::Messageboard.all).resolve.select(:id)
        end

        def topic_views(page)
          Thredded::TopicsPageView.new(forum_user, page).to_a
        end

        def set_board
          @board = Thredded::Messageboard.friendly_find!(params[:board_id])
          raise ActiveRecord::RecordNotFound unless Thredded::MessageboardPolicy.new(forum_user, @board).read?
        end

        def set_topic
          @topic = Thredded::Topic.friendly_find!(params[:id])
          raise ActiveRecord::RecordNotFound unless Thredded::TopicPolicy.new(forum_user, @topic).read?
        end

        def requested_post_page(view, total_pages)
          case params[:page].to_s
          when 'last' then total_pages
          when 'first_unread'
            read_state = view.instance_variable_get(:@read_state)
            unread_page = Thredded::UserTopicReadState.where(id: read_state.try(:id)).with_page_info.first&.first_unread_post_page if signed_in? && read_state.respond_to?(:id)
            if unread_page
              unread_page
            elsif signed_in? && read_state.respond_to?(:id)
              total_pages
            else
              1
            end
          else
            [[page_param, total_pages].min, 1].max
          end
        end
      end
    end
  end
end
