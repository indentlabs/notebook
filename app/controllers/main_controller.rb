# Controller for top-level pages of the site that do not have
# an associated model
class MainController < ApplicationController
  #layout 'landing', only: [:about_notebook, :for_writers, :for_roleplayers, :for_friends]

  before_action :authenticate_user!, only: [:dashboard, :prompts, :notes, :recent_content]
  before_action :cache_linkable_content_for_each_content_type, only: [:dashboard, :prompts]
  before_action :set_page_meta_tags

  before_action do
    if !user_signed_in? && params[:referral]
      session[:referral] = params[:referral]
    end
  end

  def index
    redirect_to(:dashboard) if user_signed_in?

    @resource ||= User.new
    @resource_name = :user
    @devise_mapping ||= Devise.mappings[:user]
  end

  def about_notebook
  end

  def comingsoon
  end

  def dashboard
    @page_title = "My notebook"

    # Trending = topics with most posts in the last 30 days
    messageboard_ids_to_exclude = [38, 26, 31, 32, 30, 33, 27]
    @most_recent_threads = Thredded::Topic
      .joins(:posts)
      .where.not(messageboard_id: messageboard_ids_to_exclude)
      .where(moderation_state: "approved")
      .where('thredded_posts.created_at > ?', 30.days.ago)
      .group('thredded_topics.id')
      .order('COUNT(thredded_posts.id) DESC')
      .includes(:messageboard)
      .limit(6)
    
    # Check if user has any content for null state detection
    cache_current_user_content
    @user_has_content = @current_user_content.values.any?(&:any?)
    
    cache_recently_edited_pages
    cache_most_edited_pages

    set_questionable_content # for questions
    generate_dashboard_analytics # for activity chart and streak

    @sidenav_expansion = 'worldbuilding'

    # Eager load image uploads for dashboard sections that render visual cards
    if @most_edited_pages
      preload_cover_images(@most_edited_pages.first(20).map { |page, _| page })
    end

    if @recently_edited_pages
      preload_cover_images(@recently_edited_pages.first(7))
    end
  end

  def table_of_contents
    @universe = Universe.find(params[:id])

    unless @universe.readable_by?(current_user)
      raise ActiveRecord::RecordNotFound
    end

    @toc_user  = @universe.user
    @page_title = "#{@universe.name} — Table of Contents"

    @can_view_private = user_signed_in? && (current_user == @universe.user || Contributor.exists?(user_id: current_user.id, universe_id: @universe.id))

    # Fetch books that belong to this universe for the Book shelf
    @books = @universe.books.where(deleted_at: nil, archived_at: nil).order(:name)
    @books = @books.is_public unless @can_view_private

    # Gather all non-deleted content in this universe
    all_pages = []
    @page_type_counts = Hash.new(0)

    Rails.application.config.content_types[:all_non_universe].each do |content_type|
      relation = content_type.name.downcase.pluralize.to_sym
      pages = @universe.send(relation).where(deleted_at: nil, archived_at: nil)
      pages = pages.is_public unless @can_view_private
      
      pages.each do |page|
        all_pages << page
        @page_type_counts[content_type.name] += 1
      end
    end

    @constellation = ReviewConstellation.for_universe(@universe, all_pages, current_user)
    @star_photos = {}
    all_pages.group_by(&:class).each do |type, pages|
      photos = ImageUpload.where(content_type: type.name, content_id: pages.map(&:id))
                          .where.not(src_file_name: [nil, ''])
      photos = photos.where(privacy: 'public') unless @can_view_private
      photos.order(:position, :id).each do |photo|
        @star_photos[[type.name, photo.content_id]] ||= photo
      end
    end

    all_pages.sort_by! { |page| page.name.to_s }
    @starred_pages = all_pages.select { |p| p.try(:favorite) }
    @other_pages   = all_pages.reject { |p| p.try(:favorite) }
    @pages_by_type = @other_pages.group_by(&:page_type)

    # Only the cards the view renders need their cover images loaded
    preload_cover_images(@starred_pages + @pages_by_type.values.flat_map { |pages| pages.first(7) })

    # Statistics
    @total_pages = all_pages.size
    @total_words = all_pages.sum { |p| p.try(:cached_word_count).to_i }
    @content_type_count = @page_type_counts.keys.size
  end

  def infostack
  end

  def sascon
  end

  def paper
    @navbar_color = '#4CAF50'

    @total_notebook_pages   = 0
    @total_pages_equivalent = 0
    @total_trees_saved      = 0

    @per_page_savings = {}

    content_types = Rails.application.config.content_types[:all] + [Timeline, Document]

    # Batch-fetch all max IDs upfront to avoid N+1 queries
    max_ids = GreenService.max_ids_for_content_types(content_types)

    content_types.each do |content_type|
      # Determine the max_id for this content type
      max_id = case content_type.name
        when 'Timeline'
          max_ids['TimelineEvent']
        when 'Document'
          nil # Document uses word count calculation, not max ID
        else
          max_ids[content_type.name]
        end

      physical_page_equivalent = GreenService.total_physical_pages_equivalent(content_type, max_id: max_id)
      tree_equivalent          = physical_page_equivalent.to_f / GreenService::SHEETS_OF_PAPER_PER_TREE

      # Use the same max_id for digital count (avoiding duplicate query)
      digital_count = case content_type.name
        when 'Document'
          max_ids['Document']
        else
          max_id || 0
        end

      @per_page_savings[content_type.name] = {
        digital: digital_count,
        pages:   physical_page_equivalent,
        trees:   tree_equivalent
      }

      @total_notebook_pages   += @per_page_savings.dig(content_type.name, :digital)
      @total_pages_equivalent += @per_page_savings.dig(content_type.name, :pages)
      @total_trees_saved      += @per_page_savings.dig(content_type.name, :trees)
    end
  end

  def prompts
    @sidenav_expansion = 'writing'
    @navbar_color = '#FF9800'
    @page_title = "Writing prompts"

    set_questionable_content # for question
  end

  # deprecated path just kept around for bookmarks for a while
  def notes
    first_document = current_user.documents.first
    redirect_to first_document ? edit_document_path(first_document) : documents_path
  end

  def recent_content
    @page_title = "Recent Activity"
    
    # Get base content with enhanced data
    cache_current_user_content
    all_content = @current_user_content.values.flatten

    # Count edits on the objects directly (if we ever use ContentChangeEvent for non-Attributes)
    direct_edit_counts = ContentChangeEvent.where(user_id: current_user.id)
                                           .where.not(content_type: 'Attribute')
                                           .group(:content_type, :content_id)
                                           .count

    # Count edits on their Attributes
    attribute_edit_counts = ContentChangeEvent.where(user_id: current_user.id, content_type: 'Attribute')
                                              .joins("INNER JOIN attributes ON attributes.id = content_change_events.content_id")
                                              .group('attributes.entity_type', 'attributes.entity_id')
                                              .count

    # Add enhanced data to each content item
    @enhanced_content = all_content.map do |content_page|
      key = [content_page.page_type, content_page.id]
      edit_count = (direct_edit_counts[key] || 0) + (attribute_edit_counts[key] || 0)

      {
        page: content_page,
        edit_count: edit_count,
        action: content_page.created_at == content_page.updated_at ? 'created' : 'updated',
        days_since_created: (Date.current - content_page.created_at.to_date).to_i,
        days_since_updated: (Date.current - content_page.updated_at.to_date).to_i,
        word_count: content_page.try(:cached_word_count) || 0
      }
    end
    
    # Apply filters
    apply_content_filters
    
    # Apply sorting
    apply_content_sorting
    
    # Generate activity analytics
    generate_activity_analytics
    
    # Pagination
    @page = params[:page]&.to_i || 1
    @per_page = params[:per_page]&.to_i || 24
    @total_pages = (@filtered_content.length.to_f / @per_page).ceil
    @paginated_content = @filtered_content.slice((@page - 1) * @per_page, @per_page) || []
    preload_cover_images(@paginated_content.map { |item| item[:page] })
    # Only the cards on this page show an image badge, so only ask them (was two queries per page owned)
    @paginated_content.each { |item| item[:has_image] = helpers.content_cover_image?(item[:page], include_private: true) }
    
    # Eager load image uploads for only the items being rendered
    pages_to_preload = @paginated_content.map { |item| item[:page] }.select { |p| p.respond_to?(:image_uploads) }
    ActiveRecord::Associations::Preloader.new(records: pages_to_preload, associations: :image_uploads).call if pages_to_preload.any?
    
    # View mode
    @view_mode = params[:view] || 'grid'
    @view_mode = 'grid' unless %w[grid list timeline].include?(@view_mode)
  end

  def for_ai_assistants
    @page_title = "Use your notebook with Claude, ChatGPT and other AI assistants"
    set_meta_tags(title: 'Connect Notebook.ai to Claude and ChatGPT',
                  description: 'Let Claude, ChatGPT and other AI assistants look up and edit your characters, ' \
                               'locations and documents, with you in control of what they can see.')
  end

  def developers
    @page_title = "Notebook.ai for developers"
    set_meta_tags(title: 'Notebook.ai API and MCP server',
                  description: 'Reference for the Notebook.ai REST API, personal access tokens, OAuth and MCP server.')
    @read_tools  = NotebookMcp::READ_TOOLS.map { |name| NotebookMcp.const_get(name) }
    @write_tools = NotebookMcp::WRITE_TOOLS.map { |name| NotebookMcp.const_get(name) }
    @prompts     = NotebookMcp.prompts
  end

  private

  def apply_content_filters
    @filtered_content = @enhanced_content
    
    # Search filter
    if params[:search].present?
      search_term = params[:search].downcase
      @filtered_content = @filtered_content.select do |item|
        item[:page].name.downcase.include?(search_term)
      end
    end
    
    # Content type filter
    if params[:content_type].present? && params[:content_type] != 'all'
      @filtered_content = @filtered_content.select do |item|
        item[:page].page_type == params[:content_type]
      end
    end
    
    # Date range filter
    if params[:date_range].present?
      case params[:date_range]
      when 'today'
        @filtered_content = @filtered_content.select { |item| item[:days_since_updated] == 0 }
      when 'week'
        @filtered_content = @filtered_content.select { |item| item[:days_since_updated] <= 7 }
      when 'month'
        @filtered_content = @filtered_content.select { |item| item[:days_since_updated] <= 30 }
      when 'year'
        @filtered_content = @filtered_content.select { |item| item[:days_since_updated] <= 365 }
      end
    end
    
    # Action filter (created vs updated)
    if params[:action_filter].present? && params[:action_filter] != 'all'
      @filtered_content = @filtered_content.select do |item|
        item[:action] == params[:action_filter]
      end
    end
  end

  def apply_content_sorting
    sort_by = params[:sort] || 'updated_at'
    sort_direction = params[:direction] || 'desc'
    
    @filtered_content = @filtered_content.sort_by do |item|
      case sort_by
      when 'name'
        item[:page].name.downcase
      when 'created_at'
        item[:page].created_at
      when 'updated_at'
        item[:page].updated_at
      when 'content_type'
        item[:page].page_type
      when 'edit_count'
        item[:edit_count]
      when 'word_count'
        item[:word_count]
      else
        item[:page].updated_at
      end
    end
    
    @filtered_content.reverse! if sort_direction == 'desc'
  end

  def generate_activity_analytics
    @total_content = @enhanced_content.length
    @total_edits = @enhanced_content.sum { |item| item[:edit_count] }
    @total_words = @enhanced_content.sum { |item| item[:word_count] }
    
    # Content type breakdown
    @content_type_stats = @enhanced_content.group_by { |item| item[:page].page_type }
      .transform_values(&:count)
      .sort_by { |_, count| -count }
    
    # Activity over time (last 7 days for recent content page)
    @daily_activity = (0..6).map do |days_ago|
      date = Date.current - days_ago.days
      activity_count = @enhanced_content.count do |item|
        item[:page].updated_at.to_date == date
      end
      [date.strftime('%m/%d'), activity_count]
    end.reverse
    
    # Most active content types
    @most_active_types = @enhanced_content.group_by { |item| item[:page].page_type }
      .transform_values { |items| items.sum { |item| item[:edit_count] } }
      .sort_by { |_, edits| -edits }
      .first(5)
      
    # Recent activity summary
    @recent_summary = {
      today: @enhanced_content.count { |item| item[:days_since_updated] == 0 },
      this_week: @enhanced_content.count { |item| item[:days_since_updated] <= 7 },
      this_month: @enhanced_content.count { |item| item[:days_since_updated] <= 30 }
    }
  end

  def generate_dashboard_analytics
    return unless user_signed_in?

    cache_current_user_content

    # Use user's timezone for date calculations
    user_today = current_user.current_date_in_time_zone

    # 30-Day Activity Chart for Dashboard
    # Batch fetch all 30 days of word counts in a single efficient query
    dates = (0..29).map { |days_ago| user_today - days_ago.days }
    @word_counts_by_date = WordCountUpdate.batch_words_written_on_dates(current_user, dates)

    @dashboard_daily_activity = dates.map do |date|
      [date.strftime('%m/%d'), @word_counts_by_date[date] || 0]
    end.reverse

    # Calculate Writing Streak (uses separate batch query for 365 days)
    calculate_writing_streak

    # Words written today - reuse data from the batch query
    @words_written_today = @word_counts_by_date[user_today] || 0

    # Daily word goal (max of active goals or default 1,000)
    @daily_word_goal = current_user.daily_word_goal

    # Words written this week (actual delta from end of last week)
    @words_written_this_week = WordCountUpdate.words_written_in_range(
      current_user,
      user_today.beginning_of_week..user_today
    )
  end

  def calculate_writing_streak
    # Use user's timezone for date calculations
    user_today = current_user.current_date_in_time_zone

    # Fetch all dates with writing activity in last 365 days in a single efficient query
    dates_with_activity = WordCountUpdate.dates_with_writing_activity(
      current_user,
      user_today - 365.days,
      user_today
    )

    # Calculate current streak from the set of dates
    @current_streak = 0
    check_date = user_today

    # Allow for "today has no activity yet" case - start checking from yesterday
    check_date -= 1.day unless dates_with_activity.include?(user_today)

    while dates_with_activity.include?(check_date) && @current_streak < 365
      @current_streak += 1
      check_date -= 1.day
    end

    # Calculate total words written in current streak
    @streak_total_words = 0
    if @current_streak > 0
      streak_start = check_date + 1.day # check_date is now one day before streak started
      @streak_total_words = WordCountUpdate.words_written_in_range(
        current_user,
        streak_start..user_today
      )
    end

    # Generate last 7 days for streak visualization
    # Reuse data from @word_counts_by_date (30-day batch) if available, otherwise fetch
    last_7_days = (0..6).map { |days_ago| user_today - days_ago.days }
    word_counts_7_days = @word_counts_by_date || WordCountUpdate.batch_words_written_on_dates(current_user, last_7_days)

    @streak_days = last_7_days.map do |day_date|
      words = word_counts_7_days[day_date] || 0
      {
        date: day_date,
        has_activity: words > 0,
        word_count: words,
        day_name: day_date.strftime('%a')[0] # First letter of day name
      }
    end.reverse
  end

  def for_writers
    @page_title = "Creating fictional worlds and everything within them"
  end

  def for_roleplayers
    @page_title = "Building campaigns and everything within them"
  end

  def feature_voting
  end

  def privacyinfo
    @sidenav_expansion = 'my account'
  end

  private

  def set_questionable_content
    # Try a handful of random pages for an unanswered question. Each try costs about five
    # queries, so trying every page could mean tens of thousands for a big notebook
    # whose pages are filled in.
    @content, @attribute_field_to_question = SerendipitousService.question_from(
      @current_user_content.except(*%w(Timeline Document)).values.flatten
    )
  end

  def set_page_meta_tags
    set_meta_tags(
      site: "The smart notebook for worldbuilders - Notebook.ai",
      page: ''
    )
  end
end
