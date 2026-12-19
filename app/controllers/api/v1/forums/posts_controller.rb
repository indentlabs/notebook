module Api
  module V1
    module Forums
      # Replies (docs/forum_api.md, "Posts").
      #
      #   POST   /api/v1/forum/topics/:topic_id/posts  reply {content, quote_post_id}
      #   GET    /api/v1/forum/posts/:id               where a post is: its topic and page (for links)
      #   PATCH  /api/v1/forum/posts/:id               edit {content}
      #   DELETE /api/v1/forum/posts/:id               delete (not a topic's first post)
      #   POST   /api/v1/forum/posts/:id/report        report to the moderators {reason}
      #   POST   /api/v1/forum/preview                 Markdown to HTML, as a post would show {content}
      class PostsController < BaseController
        before_action :require_signed_in!, except: %i[show preview]
        before_action :set_post, only: %i[show update destroy report]
        before_action :require_can_post!, only: %i[create]

        def show
          page = @post.page(user: forum_user)
          render json: {
            post_id: @post.id,
            topic:   { id: @post.postable_id, slug: @post.postable.slug, title: @post.postable.title },
            page:    page
          }
        end

        def create
          topic = Thredded::Topic.friendly_find!(params[:topic_id])
          raise ActiveRecord::RecordNotFound unless Thredded::TopicPolicy.new(forum_user, topic).read?

          content = params[:content].to_s
          if params[:quote_post_id].present?
            quoted = Thredded::PostPolicy::Scope.new(forum_user, topic.posts).resolve.find_by(id: params[:quote_post_id])
            content = "#{Thredded::ContentFormatter.quote_content(quoted.content)}#{content}" if quoted
          end

          form = Thredded::PostForm.new(user: @current_api_user, topic: topic, post_params: { content: content })
          unless Thredded::PostPolicy.new(@current_api_user, form.post).create?
            message = topic.locked? ? 'This topic is locked.' : "You can't reply to this topic."
            return render_api_error(:forbidden, topic.locked? ? 'topic_locked' : 'forbidden', message)
          end

          form.post.source = 'mobile' if form.post.respond_to?(:source=) && @credential&.first_party?
          return validation_error(form.post) unless form.save

          post = form.post.reload
          render json: { post: presenter.post(post), page: post.page(user: forum_user), held_for_moderation: post.pending_moderation? }, status: :created
        end

        def update
          return render_api_error(:forbidden, 'forbidden', "You can't edit this post.") unless Thredded::PostPolicy.new(@current_api_user, @post).update?
          return validation_error(@post) unless @post.update(content: params[:content].to_s)

          render json: { post: presenter.post(@post.reload) }
        end

        def destroy
          return render_api_error(:forbidden, 'forbidden', "You can't delete this post.") unless Thredded::PostPolicy.new(@current_api_user, @post).destroy?

          @post.destroy!
          render json: { deleted: true }
        end

        # As the website's Report button: the post goes to the moderation queue (it stays visible
        # while it waits, as on the website). The reason goes to the moderators with it.
        def report
          return render_api_error(:unprocessable_entity, 'own_post', "That's your own post.") if @post.user_id == @current_api_user.id

          report = ForumReport.new(user: @current_api_user, reportable: @post, reason: params[:reason].to_s.strip.presence)
          return validation_error(report) unless report.save

          @post.update_columns(moderation_state: Thredded::Post.moderation_states[:pending_moderation]) if @post.approved?
          render json: { reported: true }
        end

        def preview
          render json: { html: presenter.preview_html(params[:content]) }
        end

        private

        def set_post
          @post = Thredded::Post.find(params[:id])
          raise ActiveRecord::RecordNotFound unless @post.postable && Thredded::PostPolicy.new(forum_user, @post).read?
        end
      end
    end
  end
end
