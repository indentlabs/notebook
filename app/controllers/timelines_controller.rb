class TimelinesController < ApplicationController
  include ApplicationHelper
  include UploadsGalleryImages

  before_action :authenticate_user!, except: [:show]
  before_action :set_timeline, only: [:show, :edit, :update, :destroy, :toggle_archive, :toggle_favorite, :gallery, :cover]

  before_action :set_navbar_color
  before_action :set_sidenav_expansion

  before_action :require_premium_plan, only: [:new, :create]
  before_action :require_timeline_read_permission, only: [:show]
  before_action :require_timeline_edit_permission, only: [:edit, :update, :gallery, :cover]
  before_action :require_timeline_delete_permission, only: [:destroy]

  # GET /timelines
  def index
    cache_linkable_content_for_each_content_type

    # TODO: We SHOULD be just doing the below, but since it returns ContentPage stand-ins instead
    # of actual Timeline models, it's a bit wonky to get all the Timeline-specific logic in place
    # without reworking most of the views. For now, we're just grabbing timelines and contributable
    # timelines manually.
    # @timelines = @linkables_raw.fetch('Timeline', [])
    @timelines = current_user.timelines.includes(:timeline_events)

    @page_title = "My timelines"

    if @universe_scope
      @timelines = Timeline.where(universe: @universe_scope).includes(:timeline_events)
    else
      # Add in all timelines from shared universes also
      @timelines += Timeline.where(universe_id: current_user.contributable_universe_ids)
                            .where.not(id: @timelines.pluck(:id))
                            .includes(:timeline_events)
    end

    @filtered_page_tags = []
    @page_tags = PageTag.where(
      page_type: Timeline.name,
      page_id:   @timelines.pluck(:id)
    ).order(:tag)
    if params.key?(:tag)
      @filtered_page_tags = @page_tags.where(slug: params[:tag])
      @timelines = @timelines.select { |timeline| @filtered_page_tags.pluck(:page_id).include?(timeline.id) }
    end

    # if params.key?(:favorite_only)
    #   @timelines.select!(&:favorite?)
    # end

    # Precompute timeline event statistics using already-loaded associations
    @timeline_event_counts = {}
    @total_events = 0
    @event_type_counts = Hash.new(0)

    @timelines.each do |timeline|
      events = timeline.timeline_events
      count = events.size  # Uses loaded data, no query
      @timeline_event_counts[timeline.id] = count
      @total_events += count

      events.each do |event|
        type = event.respond_to?(:event_type) ? (event.event_type || 'Unspecified') : 'Unspecified'
        @event_type_counts[type] += 1
      end
    end

    # New style, using content#index view (we can wipe unused stuff from above once this is finalized)
    @content_type_class = Timeline
    @content_type_name = @content_type_class.name
    @content = @timelines
    @total_content_count = @timelines.count

    # Set up pagination variables (no actual pagination for now, but template expects them)
    @current_page = 1
    @total_pages = 1

    @folders = []
    render 'timelines/index'
  end

  def show
    @page_title = @timeline.name
  end

  # GET /timelines/1/gallery
  # The editor's Images window loads this over XHR when it first opens; a
  # plain request (no JavaScript) gets it as a page of its own.
  def gallery
    if request.xhr?
      render partial: 'timelines/gallery_panel', locals: { timeline: @timeline }
    else
      @page_title = "Images for #{@timeline.name.presence || 'Untitled Timeline'}"
    end
  end

  # GET /timelines/1/cover
  def cover
    render partial: 'timelines/edit/cover', locals: { timeline: @timeline }
  end

  # GET /timelines/new
  def new
    timeline = current_user.timelines.create(name: '', universe: @universe_scope).reload
    redirect_to edit_timeline_path(timeline)
  end

  # GET /timelines/1/edit
  def edit
    @page_title = "Editing #{@timeline.name}"
    @suggested_page_tags = []
    cache_linkable_content_for_each_content_type
    
    # Collect all unique tags from timeline events for filtering
    @timeline_event_tags = collect_timeline_event_tags
    
    # Get content already linked to other events in this timeline
    @timeline_linked_content = {}
    @timeline_content_summary = {}
    timeline_entity_ids = @timeline.timeline_events
                                   .joins(:timeline_event_entities)
                                   .pluck('timeline_event_entities.entity_type', 'timeline_event_entities.entity_id')
                                   .uniq
    
    timeline_entity_ids.group_by(&:first).each do |entity_type, entity_pairs|
      entity_ids = entity_pairs.map(&:last).uniq
      content_class = content_class_from_name(entity_type)
      next unless content_class
      
      # Original data for link modal
      @timeline_linked_content[entity_type] = content_class.where(id: entity_ids)
                                                          .where(user: current_user)
                                                          .limit(20)
      
      # Enhanced data for content summary sidebar
      # Sort in Ruby instead of SQL because some models (e.g. Document) don't have
      # a 'name' column - they have 'title' with a Ruby method aliasing it to 'name'
      all_content = content_class.where(id: entity_ids)
                                .where(user: current_user)
                                .to_a
                                .sort_by { |c| c.name.to_s.downcase }
      
      @timeline_content_summary[entity_type] = {
        count: all_content.count,
        items: all_content.first(10), # Show first 10, with expansion option
        total_items: all_content.count,
        content_class: content_class
      }
    end
  end

  # POST /timelines
  def create
    @page_title = "Create a timeline"

    # TODO this endpoint is probably just API-only, right?
    @timeline = Timeline.new(timeline_params)

    if current_user.on_premium_plan? && @timeline.save
      redirect_to @timeline, notice: 'Timeline was successfully created.'
    else
      render :new
    end
  end

  # PATCH/PUT /timelines/1
  def update
    # The gallery's no-JavaScript form posts files here; everything else on
    # the editor saves over XHR and gets JSON back.
    gallery_files = params.dig(:timeline, :image_uploads_attributes)&.values&.map { |attrs| attrs[:src] }&.compact_blank
    if gallery_files.present?
      errors = upload_gallery_images(@timeline, gallery_files)
      flash[:alert] = errors.to_sentence if errors.any?
      return redirect_to gallery_timeline_path(@timeline)
    end

    # Moving a timeline between universes is only for its owner
    attributes = @timeline.user_id == current_user.id ? timeline_params : timeline_params.except(:universe_id)

    if @timeline.update(attributes)
      update_page_tags

      render status: 200, json: @timeline.reload
    else
      render status: 501, json: @timeline.errors
    end
  end

  # DELETE /timelines/1
  def destroy
    @timeline.destroy
    redirect_to timelines_url, notice: 'Timeline was successfully destroyed.'
  end

  # POST /timelines/1/toggle_archive
  def toggle_archive
    unless @timeline.updatable_by?(current_user)
      respond_to do |format|
        format.html do
          flash[:notice] = "You don't have permission to edit that!"
          redirect_back fallback_location: @timeline
        end
        format.json { render json: { success: false, error: "Permission denied" }, status: :forbidden }
      end
      return
    end

    verb = @timeline.archived? ? "unarchived" : "archived"
    success = @timeline.archived? ? @timeline.unarchive! : @timeline.archive!

    respond_to do |format|
      if success
        format.html do
          flash[:notice] = "Timeline #{verb} successfully!"
          redirect_back fallback_location: edit_timeline_path(@timeline)
        end
        format.json { render json: { success: true, archived: @timeline.archived?, verb: verb } }
      else
        format.html do
          flash[:alert] = "Failed to #{verb.sub('ed', '')} timeline."
          redirect_back fallback_location: edit_timeline_path(@timeline)
        end
        format.json { render json: { success: false, error: "Failed to #{verb}" }, status: :unprocessable_entity }
      end
    end
  end

  # POST /timelines/1/toggle_favorite
  def toggle_favorite
    unless @timeline.updatable_by?(current_user)
      respond_to do |format|
        format.html do
          flash[:notice] = "You don't have permission to edit that!"
          redirect_back fallback_location: @timeline
        end
        format.json { render json: { success: false, error: "Permission denied" }, status: :forbidden }
      end
      return
    end

    @timeline.update(favorite: !@timeline.favorite)

    respond_to do |format|
      format.html { redirect_back(fallback_location: timelines_path) }
      format.json { render json: { success: true, favorite: @timeline.favorite } }
    end
  end

  # GET /timelines/1/tag_suggestions
  def tag_suggestions
    # Get all unique tags from both Timeline objects and TimelineEvent objects
    # This includes tags from the timeline itself AND all its events
    timeline_tags = PageTag.where(
      user: current_user,
      page_type: 'Timeline'
    ).distinct.pluck(:tag)

    event_tags = PageTag.where(
      user: current_user,
      page_type: 'TimelineEvent'
    ).distinct.pluck(:tag)

    # Combine and sort all unique tags
    all_tags = (timeline_tags + event_tags).uniq.sort

    render json: {
      suggestions: all_tags
    }
  end

  private

  def require_timeline_read_permission
    return if (current_user || User.new).can_read?(@timeline)

    redirect_to root_path, notice: "You don't have permission to view that timeline."
  end

  def require_timeline_edit_permission
    return if @timeline.updatable_by?(current_user)

    redirect_to root_path, notice: "You don't have permission to edit that!"
  end

  def require_timeline_delete_permission
    return if @timeline.deletable_by?(current_user)

    redirect_to root_path, notice: "You don't have permission to delete that!"
  end

  # TODO: move this (and the copy in ContentController) into the has_page_tags concern?
  def update_page_tags
    tag_list = page_tag_params.split(PageTag::SUBMISSION_DELIMITER)
    current_tags = @timeline.page_tags.pluck(:tag)

    tags_to_add    = tag_list - current_tags
    tags_to_remove = current_tags - tag_list

    tags_to_add.each do |tag|
      @timeline.page_tags.find_or_create_by(
        tag:  tag,
        slug: PageTagService.slug_for(tag),
        user: @timeline.user
      )
    end

    tags_to_remove.each do |tag|
      @timeline.page_tags.find_by(tag: tag)&.destroy
    end
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_timeline
    @timeline = Timeline.find(params[:id])
  end

  # Only allow a trusted parameter "white list" through.
  def timeline_params
    params.require(:timeline).except(:page_tags).permit(:name, :subtitle, :description, :notes, :private_notes, :universe_id, :archived_at, :privacy)
  end

  def page_tag_params
    params.require(:timeline).fetch(:page_tags, "")
  end

  def set_navbar_color
    @navbar_color = Timeline.hex_color.presence || '#2196F3'
  end

  def set_sidenav_expansion
    @sidenav_expansion = 'writing'
  end

  def collect_timeline_event_tags
    # Get all unique tags from timeline events with their usage counts
    tag_counts = @timeline.timeline_events
                          .reorder('')
                          .joins(:page_tags)
                          .group('page_tags.tag')
                          .count
    
    # Return array of hashes with tag name and count for easy access in view
    tag_counts.map { |tag, count| { name: tag, count: count } }
              .sort_by { |tag_data| tag_data[:name].downcase }
  end
end
