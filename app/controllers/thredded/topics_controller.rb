# frozen_string_literal: true

# Override Thredded::TopicsController to fix N+1 queries
module Thredded
  class TopicsController < Thredded::ApplicationController
    include Thredded::NewTopicParams
    include Thredded::NewPostParams

    before_action :thredded_require_login!,
                  only: %i[edit new update create destroy follow unfollow unread]

    before_action :verify_messageboard,
                  only: %i[index search unread]

    before_action :use_topic_messageboard,
                  only: %i[show edit update destroy follow unfollow]

    after_action :update_user_activity

    after_action :verify_authorized, except: %i[search unread]
    after_action :verify_policy_scoped, except: %i[show new create edit update destroy follow unfollow]

    def index
      page_scope = policy_scope(messageboard.topics)
        .order_sticky_first.order_recently_posted_first
        .includes(:categories, :last_user, :user)
        .send(Kaminari.config.page_method_name, current_page)
      return redirect_to(last_page_params(page_scope)) if page_beyond_last?(page_scope)
      @topics = Thredded::TopicsPageView.new(thredded_current_user, page_scope)
      @new_topic = init_new_topic
    end

    def unread
      page_scope = topics_scope
        .unread(thredded_current_user)
        .order_followed_first(thredded_current_user).order_recently_posted_first
        .includes(:categories, :last_user, :user)
        .send(Kaminari.config.page_method_name, current_page)
      return redirect_to(last_page_params(page_scope)) if page_beyond_last?(page_scope)
      @topics = Thredded::TopicsPageView.new(thredded_current_user, page_scope)
      @new_topic = init_new_topic
    end

    def search
      @query = params[:q].to_s
      page_scope = topics_scope
        .search_query(@query)
        .order_recently_posted_first
        .includes(:categories, :last_user, :user)
        .send(Kaminari.config.page_method_name, current_page)
      return redirect_to(last_page_params(page_scope)) if page_beyond_last?(page_scope)
      @topics = Thredded::TopicsPageView.new(thredded_current_user, page_scope)
    end

    def show
      authorize topic, :read?
      return redirect_to(canonical_topic_params) unless params_match?(canonical_topic_params)
      page_scope = policy_scope(topic.posts)
        .order_oldest_first
        # Include user with avatar attachment to prevent N+1 on post.user.image_url
        # Include promotions to prevent N+1 on post.user.on_premium_plan?
        .includes(user: [{ avatar_attachment: :blob }, :promotions])
        .includes(:messageboard)
        .send(Kaminari.config.page_method_name, current_page)
      return redirect_to(last_page_params(page_scope)) if page_beyond_last?(page_scope)
      @posts = Thredded::TopicPostsPageView.new(thredded_current_user, topic, page_scope)
      Thredded::UserTopicReadState.touch!(thredded_current_user.id, page_scope.last) if thredded_signed_in?
      @new_post = Thredded::PostForm.new(user: thredded_current_user, topic: topic, post_params: new_post_params)
    end

    def new
      @new_topic = Thredded::TopicForm.new(new_topic_params)
      authorize_creating @new_topic.topic
      return redirect_to(canonical_messageboard_params) unless params_match?(canonical_messageboard_params)
      render
    end

    def category
      authorize_reading messageboard
      @category = messageboard.categories.friendly.find(params[:category_id])
      @topics = Thredded::TopicsPageView.new(
        thredded_current_user,
        policy_scope(@category.topics)
          .unstuck
          .order_recently_posted_first
          .send(Kaminari.config.page_method_name, current_page)
      )
      render :index
    end

    def create
      @new_topic = Thredded::TopicForm.new(new_topic_params)
      authorize_creating @new_topic.topic
      if @new_topic.save
        redirect_to next_page_after_create(params[:next_page])
      else
        render :new
      end
    end

    def edit
      authorize topic, :update?
      return redirect_to(canonical_topic_params) unless params_match?(canonical_topic_params)
      @edit_topic = Thredded::EditTopicForm.new(user: thredded_current_user, topic: topic)
    end

    def update
      topic.assign_attributes(topic_params_for_update)
      authorize topic, :update?
      if topic.messageboard_id_changed?
        topic.messageboard = Thredded::Messageboard.find(topic.messageboard_id)
        authorize topic.messageboard, :post?
      end
      @edit_topic = Thredded::EditTopicForm.new(user: thredded_current_user, topic: topic)
      if @edit_topic.save
        redirect_to messageboard_topic_url(topic.messageboard, topic),
                    notice: t('thredded.topics.updated_notice')
      else
        render :edit
      end
    end

    def destroy
      authorize topic, :destroy?
      topic.destroy!
      redirect_to messageboard_topics_path(messageboard),
                  notice: t('thredded.topics.deleted_notice')
    end

    def follow
      authorize topic, :read?
      Thredded::UserTopicFollow.create_unless_exists(thredded_current_user.id, topic.id)
      follow_change_response(following: true)
    end

    def unfollow
      authorize topic, :read?
      Thredded::UserTopicFollow.find_by(topic_id: topic.id, user_id: thredded_current_user.id).try(:destroy)
      follow_change_response(following: false)
    end

    private

    def next_page_after_create(next_page)
      case next_page
      when 'messageboard', '', nil
        return messageboard_topics_path(messageboard)
      when 'topic'
        messageboard_topic_path(messageboard, @new_topic.topic)
      when %r{\A/[^/\\[:space:][:cntrl:]]\S*\z}
        next_page
      else
        fail "Unexpected value for next page: #{next_page.inspect}"
      end
    end

    def in_messageboard?
      params.key?(:messageboard_id)
    end

    def init_new_topic
      return unless in_messageboard?
      form = Thredded::TopicForm.new(messageboard: messageboard, user: thredded_current_user)
      form if policy(form.topic).create?
    end

    def verify_messageboard
      return unless in_messageboard?
      authorize_reading messageboard
      return if params_match?(canonical_messageboard_params)
      skip_policy_scope
      redirect_to(canonical_messageboard_params)
    end

    def canonical_messageboard_params
      { messageboard_id: messageboard.slug }
    end

    def canonical_topic_params
      { messageboard_id: messageboard.slug, id: topic.slug }
    end

    def follow_change_response(following:)
      notice = following ? t('thredded.topics.followed_notice') : t('thredded.topics.unfollowed_notice')
      respond_to do |format|
        format.html { redirect_to messageboard_topic_url(messageboard, topic), notice: notice }
        format.json { render(json: { follow: following }) }
      end
    end

    def topic
      @topic ||= Thredded::Topic.friendly_find!(params[:id])
    end

    def use_topic_messageboard
      @messageboard = topic.messageboard
    end

    # Thredded permits locked/sticky for anyone who can post or edit a topic,
    # so drop them unless the user can moderate the messageboard. Otherwise a
    # topic's author could pin or lock their own topic.
    def new_topic_params
      permitted = super
      return permitted if can_moderate_messageboard?(messageboard)
      permitted.except(:locked, :sticky)
    end

    def topic_params_for_update
      permitted = params
        .require(:topic)
        .permit(:title, :locked, :sticky, :messageboard_id, category_ids: [])
      return permitted if can_moderate_messageboard?(topic.messageboard)
      permitted.except(:locked, :sticky)
    end

    def can_moderate_messageboard?(board)
      Thredded::MessageboardPolicy.new(thredded_current_user, board).moderate?
    end

    def current_page
      (params[:page] || 1).to_i
    end
  end
end
