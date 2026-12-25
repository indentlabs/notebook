class UsersController < ApplicationController
  before_action :set_user, only: [:show, :followers, :following, :tag]

  def index
    redirect_to new_session_path(User)
  end

  def show
    @sidenav_expansion = 'community'

    # Load all profile data
    load_user_content
    load_user_activity
    load_user_social_data
    load_user_collections
    load_user_statistics
  end

  Rails.application.config.content_types[:all].each do |content_type|
    content_type_name = content_type.name.downcase.pluralize.to_sym # :characters, :items, etc
    define_method content_type_name do
      set_user

      # We return early if set_user already rendered or redirected
      return if performed?

      # Optimized: Only load images for content that will be displayed
      @content_type = content_type
      @content_list = @user.send(content_type_name)
                           .includes(:page_tags, :image_uploads, :user)
                           .is_public
                           .order(:name, :id)
                           .paginate(page: params[:page], per_page: 20)

      # Preload the overview field values backing #description in one batch so
      # rendering each card doesn't run its own attribute lookups
      content_type.preload_overview_field_values(@content_list.to_a)

      # Cards render through content_image_tag; preload what it needs
      preload_cover_images(@content_list.to_a)

      render_content_list
    end
  end

  # Timeline isn't in content_types[:all] but some users have it as favorite_page_type
  def timelines
    set_user
    return if performed?

    @content_type = Timeline
    @content_list = @user.timelines
                         .includes(:page_tags, :user)
                         .where(privacy: 'public')
                         .order(:name, :id)
                         .paginate(page: params[:page], per_page: 20)


    render_content_list
  end

  # PATCH /users/update_timezone
  # Sets the account's time zone from the device it's being used on. iana is the device's zone
  # (from Intl), or time_zone a zone from the settings list. With chosen=true the person asked for
  # it (the notice offered to switch when the device's zone changed); otherwise it's automatic and
  # only applies to an account still on the UTC default it started with, never to a zone they picked.
  def update_timezone
    return head :unauthorized unless user_signed_in?

    zone = TimeZoneResolver.rails_name_for(params[:iana])
    zone ||= params[:time_zone] if ActiveSupport::TimeZone.all.map(&:name).include?(params[:time_zone].to_s)
    return head :unprocessable_entity if zone.nil?

    if ActiveModel::Type::Boolean.new.cast(params[:chosen])
      current_user.update!(time_zone: zone, time_zone_chosen_at: Time.current)
    elsif !current_user.time_zone_chosen? && current_user.time_zone == 'UTC'
      current_user.update!(time_zone: zone)
    else
      return render json: { time_zone: current_user.time_zone, updated: false }
    end

    render json: { time_zone: zone, updated: true }
  end

  def delete_my_account # :(
    unless user_signed_in?
      redirect_to(root_path, notice: "You must be signed in to do that!")
      return
    end

    # Cancel every billable subscription on Stripe so we don't keep charging them
    SubscriptionService.billable_stripe_subscriptions(current_user.stripe_customer_id).each do |stripe_subscription|
      Stripe::Subscription.cancel(stripe_subscription.id)
    end

    report_user_deletion_to_slack(current_user)

    current_user.avatar.purge
    
    # Immediately mark the user as deleted and inactive
    current_user.update(deleted_at: DateTime.current)

    # Destroy the user and all of its content
    # TODO this can take quite a while for active users, so it should be moved to a background job
    current_user.destroy!

    sign_out(current_user)

    redirect_to(root_path, notice: 'Your account has been deleted. We will miss you greatly!')
  end

  def report_user_deletion_to_slack user
    return unless Rails.env == 'production'
    slack_hook = ENV['SLACK_HOOK']
    return unless slack_hook

    notifier = Slack::Notifier.new slack_hook,
      channel: '#analytics',
      username: 'tristan'

    notifier.ping ":bomb: :bomb: :bomb: #{user.email.split('@').first}@ (##{user.id}) just deleted their account."
  end

  # Follower lists can be huge (everyone follows user 5 on signup), so only the newest
  # FOLLOW_LIST_PER_PAGE * FOLLOW_LIST_MAX_PAGES of them can be paged through.
  FOLLOW_LIST_PER_PAGE = 100
  FOLLOW_LIST_MAX_PAGES = 50

  def followers
    @followers = paginate_follow_list(
      @user.followers_newest_first.includes(:thredded_user_detail, :promotions, avatar_attachment: :blob),
      @user.followers_count
    )
  end

  def following
    @following = paginate_follow_list(
      @user.followed_users_newest_first.includes(:thredded_user_detail, avatar_attachment: :blob),
      @user.following_count
    )
  end
  
  def tag
    @tag_slug = params[:tag_slug]

    # Slugs are always stored lowercase, so direct equality works
    @tag = PageTag.where(user_id: @user.id)
                  .where(slug: @tag_slug.downcase)
                  .first

    if @tag.nil?
      redirect_url = @user.username.present? ? profile_by_username_path(username: @user.username) : user_path(@user)
      return redirect_to(redirect_url, notice: 'That tag does not exist.', status: :not_found)
    end

    # Find all public content with this tag
    @tagged_content = []

    # Go through each content type and find items with this tag
    # Use two-step approach: first get page IDs, then query content (matches BrowseController pattern)
    Rails.application.config.content_types[:all].each do |content_type|
      tag_page_ids = PageTag.where(user_id: @user.id)
                            .where(page_type: content_type.name)
                            .where(slug: @tag_slug.downcase)
                            .pluck(:page_id)

      if tag_page_ids.any?
        content_pages = content_type.where(id: tag_page_ids)
                                    .where(privacy: 'public')
                                    .where(user_id: @user.id)
                                    .order(:name)

        @tagged_content << {
          type: content_type.name,
          icon: content_type.icon,
          color: content_type.color,
          content: content_pages
        } if content_pages.any?
      end
    end

    # Add documents and timelines if they have the tag
    # Handle documents separately since they don't use the common content type structure
    document_page_ids = PageTag.where(user_id: @user.id)
                               .where(page_type: 'Document')
                               .where(slug: @tag_slug.downcase)
                               .pluck(:page_id)

    if document_page_ids.any?
      documents = Document.where(id: document_page_ids)
                          .where(privacy: 'public')
                          .where(user_id: @user.id)
                          .order(:title) # Documents use 'title' instead of 'name'

      @tagged_content << {
        type: 'Document',
        icon: 'description',
        color: 'blue',
        content: documents
      } if documents.any?
    end

    # Handle timelines separately since they don't use the common content type structure
    timeline_page_ids = PageTag.where(user_id: @user.id)
                               .where(page_type: 'Timeline')
                               .where(slug: @tag_slug.downcase)
                               .pluck(:page_id)

    if timeline_page_ids.any?
      timelines = Timeline.where(id: timeline_page_ids)
                          .where(privacy: 'public')
                          .where(user_id: @user.id)
                          .order(:name)

      @tagged_content << {
        type: 'Timeline',
        icon: 'timeline',
        color: 'blue',
        content: timelines
      } if timelines.any?
    end
    
    # Cards render through content_image_tag; preload what it needs
    preload_cover_images(@tagged_content.flat_map { |group| group[:content].to_a })

    @sidenav_expansion = 'community'
  end

  private

  # Even indexed, an OFFSET has to step over every row before it, so deep pages of a huge list
  # stay expensive; hence the cap. Pages past it (or past the end) show the last page. The total
  # comes from the counter cache: will_paginate would otherwise COUNT the whole list on every page.
  def paginate_follow_list(users, total_count)
    total_entries = [total_count.to_i, FOLLOW_LIST_PER_PAGE * FOLLOW_LIST_MAX_PAGES].min
    last_page     = [(total_entries.to_f / FOLLOW_LIST_PER_PAGE).ceil, 1].max
    page          = params[:page].to_i.clamp(1, last_page)

    users.paginate(page: page, per_page: FOLLOW_LIST_PER_PAGE, total_entries: total_entries)
  end

  def render_content_list
    respond_to do |format|
      format.html { render :content_list }
      format.json do
        render json: {
          html: render_to_string(partial: 'users/content_batch', formats: [:html]),
          next_url: @content_list.next_page ? url_for(page: @content_list.next_page, format: nil) : nil
        }
      end
    end
  end

  def set_user
    @user    = User.find_by(user_params)
    return redirect_to(root_path, notice: 'That user does not exist.', status: :not_found) if @user.nil?
    return redirect_to(root_path, notice: 'That user has chosen to hide their profile.') if @user.private_profile?
    return redirect_to(root_path, notice: 'That user has had their profile hidden.') if @user.thredded_user_detail.moderation_state == 'blocked'

    @accent_color     = @user.favorite_page_type_color
    @accent_icon      = @user.favorite_page_type_icon
  end

  def user_params
    params.permit(:id, :username)
  end
  
  # Data loading methods for profile sections
  
  def load_user_content
    @content = @user.public_content.select { |type, list| list.any? }
    @tabs = @content.keys
    @popular_tags = get_popular_public_tags_for_user(@user)
    @favorite_content = @user.favorite_page_type? ? @user.send(@user.favorite_page_type.downcase.pluralize).is_public : []
    
    # Get featured universes (top 3 most recently updated)
    @featured_universes = @user.universes.is_public.order(updated_at: :desc).limit(3) if @user.respond_to?(:universes)
    @featured_universes ||= []
  end
  
  def load_user_activity
    # Optimized: Use joins to filter at database level
    @feed = ContentPageShare
      .includes(:content_page, :share_comments)
      .where(user_id: @user.id)
      .where(privacy: 'public')
      .order('created_at DESC')
      .limit(100)
    
    # Optimized: Get public content directly
    @stream = @user.recent_public_content_list(limit: 20)
    
    # Skip recent edits - we don't want to show "made an edit" activities
    @recent_edits = []
    
    # Forum activity (if Thredded is available)
    if defined?(Thredded::Post)
      @recent_forum_posts = Thredded::Post
        .includes(:postable, :messageboard)
        .where(user_id: @user.id, moderation_state: 'approved')
        .order(created_at: :desc)
        .limit(10)
    else
      @recent_forum_posts = []
    end
    
    # Combine all activities for unified timeline (excluding edits)
    @unified_activity = build_unified_activity_timeline
  end
  
  def load_user_social_data
    @followers_count = @user.followers_count
    @following_count = @user.following_count

    # Loaded here so the view's any? checks don't each run a query of their own
    @followers = @user.followers_newest_first.includes(avatar_attachment: :blob).limit(12).to_a
    @following = @user.followed_users_newest_first.includes(avatar_attachment: :blob).limit(12).to_a
    
    # Optimized: Check follows and blocks efficiently
    if user_signed_in?
      @is_following = UserFollowing.exists?(user_id: current_user.id, followed_user_id: @user.id)
      @is_blocked = UserBlocking.exists?(user_id: current_user.id, blocked_user_id: @user.id)
      # Cache followed user IDs to prevent N+1 in view mutual connection checks
      @current_user_following_ids = current_user.user_followings.pluck(:followed_user_id)
      @mutual_follow_count = @user.followed_users.where(id: current_user.user_followings.select(:followed_user_id)).count
    else
      @is_following = false
      @is_blocked = false
      @current_user_following_ids = []
      @mutual_follow_count = 0
    end
  end
  
  def load_user_collections
    # Collections user maintains (only public ones visible on profile)
    @maintained_collections = @user.page_collections.where(privacy: 'public').with_attached_header_image.order(updated_at: :desc)
    
    # Collections user is published in
    @published_in_collections = @user.published_in_page_collections.with_attached_header_image.limit(20)
  end
  
  def load_user_statistics
    # Calculate user statistics
    @total_public_pages = @content.values.map(&:count).sum
    @total_words = calculate_total_word_count
    @join_date = @user.created_at
    @last_active = [@user.updated_at, @user.current_sign_in_at].compact.max
    
    # Activity streak
    @activity_streak = calculate_activity_streak
  end
  
  def calculate_total_word_count
    total = 0
    @content.each do |content_type, pages|
      pages.each do |page|
        total += page.cached_word_count if page.respond_to?(:cached_word_count) && page.cached_word_count
      end
    end
    total
  end
  
  def calculate_activity_streak
    # Calculate consecutive days of activity (only from content shares since edits are excluded)
    activity_dates = @feed.map(&:created_at).map(&:to_date).uniq.sort.reverse
    
    streak = 0
    current_date = Date.current
    
    activity_dates.each do |date|
      if date == current_date
        streak += 1
        current_date -= 1.day
      else
        break
      end
    end
    
    streak
  end
  
  def build_unified_activity_timeline
    activities = []
    
    # Add content shares
    @feed.each do |share|
      activities << {
        type: 'share',
        created_at: share.created_at,
        data: share
      }
    end
    
    # Add recent edits
    @recent_edits.each do |edit|
      activities << {
        type: 'edit',
        created_at: edit.created_at,
        data: edit
      }
    end
    
    # Add forum posts
    @recent_forum_posts.each do |post|
      activities << {
        type: 'forum_post',
        created_at: post.created_at,
        data: post
      }
    end
    
    # Sort by most recent first
    activities.sort_by { |activity| activity[:created_at] }.reverse.first(20)
  end

  # Get most popular tags for a user's public content
  def get_popular_public_tags_for_user(user, limit: 10)
    # Find page tags attached to public content
    public_page_tags = []
    
    # For each content type, find public pages with tags
    Rails.application.config.content_types[:all].each do |content_type|
      # Skip if a user has no pages of this type
      next unless user.respond_to?(content_type.name.downcase.pluralize)
      
      # Get all public pages of this content type
      public_pages = user.send(content_type.name.downcase.pluralize).is_public
      
      # Skip if there are no public pages
      next if public_pages.empty?
      
      # Find all page tags for these pages
      tag_ids = PageTag.where(page_type: content_type.name, page_id: public_pages.pluck(:id)).pluck(:id)
      public_page_tags.concat(tag_ids) if tag_ids.any?
    end
    
    # Also include Document and Timeline tags if they're public
    public_documents = user.documents.where(privacy: 'public')
    if public_documents.any?
      document_tag_ids = PageTag.where(page_type: 'Document', page_id: public_documents.pluck(:id)).pluck(:id)
      public_page_tags.concat(document_tag_ids) if document_tag_ids.any?
    end
    
    public_timelines = user.timelines.where(privacy: 'public')
    if public_timelines.any?
      timeline_tag_ids = PageTag.where(page_type: 'Timeline', page_id: public_timelines.pluck(:id)).pluck(:id)
      public_page_tags.concat(timeline_tag_ids) if timeline_tag_ids.any?
    end
    
    # If we have tags, find the most popular ones
    return [] if public_page_tags.empty?
    
    # Get the actual tags
    PageTag.where(id: public_page_tags)
           .select('tag, slug, COUNT(*) as usage_count')
           .group(:tag, :slug)
           .order('usage_count DESC')
           .limit(limit)
  end
end
