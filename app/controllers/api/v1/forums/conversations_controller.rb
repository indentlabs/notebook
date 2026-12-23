module Api
  module V1
    module Forums
      # Private messages (Thredded's private topics; docs/forum_api.md, "Private messages").
      #
      #   GET    /api/v1/forum/conversations           this person's conversations (?page)
      #   POST   /api/v1/forum/conversations           start one {title, content, user_ids}
      #   GET    /api/v1/forum/conversations/:id       a conversation and a page of messages (?page = n or last)
      #   POST   /api/v1/forum/conversations/:id/posts reply {content}
      #   PATCH  /api/v1/forum/messages/:id            edit your message {content}
      #   DELETE /api/v1/forum/messages/:id            delete your message (not the first)
      #   POST   /api/v1/forum/messages/:id/report     report a message to the moderators {reason}
      class ConversationsController < BaseController
        before_action :require_signed_in!
        before_action :set_conversation, only: %i[show reply]
        before_action :set_message, only: %i[update_message destroy_message report_message]
        before_action :require_can_post!, only: %i[create reply]

        def index
          page = Thredded::PrivateTopic.distinct.for_user(@current_api_user)
                                       .order_recently_posted_first
                                       .includes(:last_user, :user, :users)
                                       .kaminari_page(page_param).per(ForumApiPresenter::TOPICS_PER_PAGE)
          conversations = page.with_read_states(@current_api_user).map { |topic, read_state| presenter.conversation(topic, read_state) }

          render json: { conversations: conversations, pagination: presenter.pagination(page) }
        end

        def show
          scope       = @conversation.posts.order_oldest_first
          total_pages = [(scope.count.to_f / ForumApiPresenter::POSTS_PER_PAGE).ceil, 1].max
          page_number = params[:page].to_s == 'last' || params[:page].blank? ? total_pages : [[page_param, total_pages].min, 1].max
          page        = scope.includes(:user).kaminari_page(page_number).per(ForumApiPresenter::POSTS_PER_PAGE)
          posts       = page.to_a

          Thredded::UserPrivateTopicReadState.touch!(@current_api_user.id, posts.last) if posts.any?
          read_state = Thredded::UserPrivateTopicReadState.find_by(user_id: @current_api_user.id, postable_id: @conversation.id)

          first_post_id = @conversation.posts.order_oldest_first.first&.id
          render json: {
            conversation: presenter.conversation(@conversation, read_state),
            messages:     posts.reject { |post| blocked_user_ids.include?(post.user_id) }.map { |post| presenter.private_post(post, first_post_id: first_post_id) },
            pagination:   { page: page_number, total_pages: total_pages, per_page: ForumApiPresenter::POSTS_PER_PAGE }
          }
        end

        def create
          form = Thredded::PrivateTopicForm.new(
            title:    params[:title].to_s,
            content:  params[:content].to_s,
            user_ids: Array(params[:user_ids]).map(&:to_s),
            user:     @current_api_user
          )
          unless Thredded::PrivateTopicPolicy.new(@current_api_user, form.private_topic).create?
            return render_api_error(:forbidden, 'forbidden', "You can't start a conversation right now.")
          end
          if (Array(params[:user_ids]).map(&:to_i) - [@current_api_user.id]).empty?
            return render_api_error(:unprocessable_entity, 'invalid', 'Choose who to send the message to.')
          end
          return validation_error(form) unless form.save

          conversation = form.private_topic.reload
          read_state = Thredded::UserPrivateTopicReadState.find_by(user_id: @current_api_user.id, postable_id: conversation.id)
          render json: { conversation: presenter.conversation(conversation, read_state), message: presenter.private_post(form.post.reload) }, status: :created
        end

        def reply
          form = Thredded::PrivatePostForm.new(user: @current_api_user, topic: @conversation, post_params: { content: params[:content].to_s })
          unless Thredded::PrivatePostPolicy.new(@current_api_user, form.post).create?
            return render_api_error(:forbidden, 'forbidden', "You can't reply in this conversation.")
          end
          return validation_error(form.post) unless form.save

          render json: { message: presenter.private_post(form.post.reload) }, status: :created
        end

        def update_message
          return render_api_error(:forbidden, 'forbidden', "You can't edit this message.") unless Thredded::PrivatePostPolicy.new(@current_api_user, @message).update?
          return validation_error(@message) unless @message.update(content: params[:content].to_s)

          render json: { message: presenter.private_post(@message.reload) }
        end

        def destroy_message
          return render_api_error(:forbidden, 'forbidden', "You can't delete this message.") unless Thredded::PrivatePostPolicy.new(@current_api_user, @message).destroy?

          @message.destroy!
          render json: { deleted: true }
        end

        def report_message
          return render_api_error(:unprocessable_entity, 'own_post', "That's your own message.") if @message.user_id == @current_api_user.id

          report = ForumReport.new(user: @current_api_user, reportable: @message, reason: params[:reason].to_s.strip.presence)
          return validation_error(report) unless report.save

          render json: { reported: true }
        end

        private

        def set_conversation
          @conversation = Thredded::PrivateTopic.friendly_find!(params[:id])
          raise ActiveRecord::RecordNotFound unless Thredded::PrivateTopicPolicy.new(@current_api_user, @conversation).read?
        end

        def set_message
          @message = Thredded::PrivatePost.find(params[:id])
          raise ActiveRecord::RecordNotFound unless @message.postable && Thredded::PrivatePostPolicy.new(@current_api_user, @message).read?
        end
      end
    end
  end
end
