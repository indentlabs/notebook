# frozen_string_literal: true

# TODO: we should probably spin off an Api::ContentController for #api_sort and anything else 
#       api-wise we need
class ContentController < ApplicationController
  include UploadsGalleryImages
  include FiltersByPageTags

  before_action :authenticate_user!, except: [:show, :changelog, :api_sort] \
    + Rails.application.config.content_types[:all_non_universe].map { |type| type.name.downcase.pluralize.to_sym }

  skip_before_action :cache_most_used_page_information, only: [
    :name_field_update, :text_field_update, :tags_field_update, :universe_field_update, :api_sort
  ]

  before_action :cache_linkable_content_for_each_content_type, only: [:new, :edit]

  before_action :set_attributes_content_type, only: [:attributes, :export_template, :reset_template]

  before_action :set_navbar_color, except: [:api_sort]
  before_action :set_navbar_actions, except: [:deleted, :api_sort]
  before_action :set_sidenav_expansion, except: [:api_sort]

  FIELD_UPDATE_ACTIONS = [
    :link_field_update, :name_field_update, :text_field_update, :tags_field_update, :universe_field_update
  ].freeze
  before_action :set_entity, only: FIELD_UPDATE_ACTIONS
  before_action :require_field_update_permission, only: FIELD_UPDATE_ACTIONS

  def index
    @content_type_class = content_type_from_controller(self.class)
    @content_type_name  = @content_type_class.name
    pluralized_content_name = @content_type_class.name.downcase.pluralize

    @page_title = "My #{pluralized_content_name}"

    # Create the default fields for this user if they don't have any already
    # TODO: uh, this probably doesn't belong here!
    @content_type_class.attribute_categories(current_user)

    # Sorted, filtered and paginated in the database: only the 50 pages shown are loaded
    pages = content_index_scope(@content_type_class)

    @show_scope_notice = @universe_scope.present? && @content_type_class != Universe

    # Filter before paginating, so the tag menu lists tags from every page, not just this one
    pages = filter_by_page_tags(pages, page_type: @content_type_name)
    pages = pages.where(favorite: true) if params.key?(:favorite_only)
    @total_content_count = pages.count

    # Favorites always first, then by the selected sort option
    favorites_first = Arel.sql("CASE WHEN #{@content_type_class.table_name}.favorite THEN 0 ELSE 1 END")
    pages = case params[:sort]
            when 'alphabetical' then pages.order(favorites_first, Arel.sql("LOWER(#{@content_type_class.table_name}.name)"), :id)
            when 'created_at'   then pages.order(favorites_first, created_at: :desc, id: :desc)
            else                     pages.order(favorites_first, updated_at: :desc, id: :desc)
            end

    per_page = 50
    @current_page = [params[:page].to_i, 1].max
    @total_pages = (@total_content_count.to_f / per_page).ceil

    # The views expect the same generic ContentPage rows the sidebar lists use
    fields = ContentPage.polymorphic_content_fields.map(&:to_s)
    fields.push 'universe_id' unless @content_type_class == Universe
    @content = pages.offset((@current_page - 1) * per_page).limit(per_page).map do |page|
      ContentPage.new(page.attributes.slice(*fields).merge('page_type' => @content_type_name))
    end
    @folders = current_user
      .folders
      .where(context: @content_type_name, parent_folder_id: nil)
      .order('title ASC')

    # Only load expensive features if we have content to show
    if @content.any?
      # Like the dashboard, try several pages: one random page is often already filled in.
      @questioned_content, @attribute_field_to_question = SerendipitousService.question_from(@content)

      # One query per association for the page of cards (see content_image_tag)
      preload_cover_images(@content)
    end

    # Uh, do we ever actually make JSON requests to logged-in user pages?
    respond_to do |format|
      format.html { render 'content/index' }
      format.json { render json: @content }
    end
  end

  def show
    content_type = content_type_from_controller(self.class)
    return redirect_to(root_path, notice: "That page doesn't exist!", status: :not_found) unless valid_content_types.include?(content_type.name)

    @content = content_type.find_by(id: params[:id])
    return redirect_to(root_path, notice: "You don't have permission to view that content.", status: :not_found) if @content.nil?

    return redirect_to(root_path) if @content.user.nil? # deleted user's content
    return if ENV.key?('CONTENT_BLACKLIST') && ENV['CONTENT_BLACKLIST'].split(',').include?(@content.user.try(:email))

    @serialized_content = ContentSerializer.new(@content, viewing_user: current_user)

    # For basil images, assume they're all public for now since there's no privacy column
    @basil_images = BasilCommission.where(entity: @content)
                                   .where.not(saved_at: nil)

    if @content.updatable_by?(current_user)
      @suggested_page_tags = (
        current_user.page_tags.where(page_type: content_type.name).pluck(:tag) +
          PageTagService.suggested_tags_for(content_type.name)
        ).uniq
    end

    # Calculate counts for "Dive Deeper" navigation items (used in sidebar and content views)
    # Gallery count
    @gallery_count = 0
    if @content.respond_to?(:image_uploads)
      @gallery_count += (current_user && @content.updatable_by?(current_user) ?
        @content.image_uploads.count :
        @content.image_uploads.where(privacy: 'public').count) rescue 0
    end
    @gallery_count += @basil_images.count

    # The associations and timelines tabs name other pages, so they only list ones the viewer can read
    viewer = current_user

    # Associations count
    @visible_references = []
    if @content.respond_to?(:incoming_page_references)
      @visible_references = @content.incoming_page_references.limit(50).visible_to(viewer)
    end
    @associations_count = @visible_references.size
    if @content.respond_to?(:document_entities)
      @associations_count += @content.document_entities
        .joins(:document)
        .merge(Document.public_or_owned_by(current_user))
        .distinct
        .count('documents.id')
    end

    # Collections count
    @collections_count = 0
    if @content.respond_to?(:page_collections)
      @collections_count = @content.page_collections
        .joins(:collection)
        .where('collections.published = ?', true)
        .count rescue 0
    elsif @content.respond_to?(:collections)
      @collections_count = @content.collections.count rescue 0
    end

    # Timelines count
    @linked_timelines = []
    if @content.respond_to?(:incoming_page_references)
      @linked_timelines = @content.incoming_page_references
        .where(referencing_page_type: 'Timeline')
        .limit(50)
        .visible_to(viewer)
        .map(&:referencing_page)
        .uniq
    end
    @mentioned_in_timelines = []
    if @content.respond_to?(:timeline_events)
      @mentioned_in_timelines = @content.timeline_events
        .includes(:timeline)
        .limit(50)
        .map(&:timeline)
        .compact
        .uniq
        .select { |timeline| timeline.readable_by?(viewer) }
    end
    @timelines_count = @linked_timelines.size + @mentioned_in_timelines.size

    # Shares count
    @shares_count = 0
    begin
      if @content.respond_to?(:content_page_shares)
        @shares_count = @content.content_page_shares.count
      end
    rescue
      # ContentPageShare model might not exist
    end

    # Universe-specific counts
    if @content.is_a?(Universe)
      @documents_count = @content.documents_listable_by(current_user).count
      @books_count = @content.books.count

      # Universes contain timelines as well as being referenced by them
      @timelines_count += @content.timelines.count

      @in_this_universe_count = 0
      Rails.application.config.content_types[:all_non_universe].each do |content_type|
        @in_this_universe_count += @content.send(content_type.name.downcase.pluralize).count
      end
    end

    if @content.readable_by?(current_user)
      respond_to do |format|
        format.html { render 'content/show', locals: { content: @content } }
        format.json { render json: @serialized_content.data }
      end
    else
      return redirect_to root_path, notice: "You don't have permission to view that content."
    end
  end


  def references
    content_type = content_type_from_controller(self.class)
    return redirect_to(root_path, notice: "That page doesn't exist!") unless valid_content_types.include?(content_type.name)

    @content = content_type.find_by(id: params[:id])
    return redirect_to(root_path, notice: "You don't have permission to view that content.") if @content.nil?

    return redirect_to(root_path) if @content.user.nil? # deleted user's content    
    return if ENV.key?('CONTENT_BLACKLIST') && ENV['CONTENT_BLACKLIST'].split(',').include?(@content.user.try(:email))
    return redirect_to(root_path, notice: "You don't have permission to view that content.") unless current_user.can_read?(@content)

    @serialized_content = ContentSerializer.new(@content, viewing_user: current_user)

    analysis_ids = DocumentEntity.where(entity: @content).pluck(:document_analysis_id)
    document_ids = DocumentAnalysis.where(id: analysis_ids).pluck(:document_id)
    @documents = Document.where(id: document_ids).public_or_owned_by(current_user)
    @references = @content.incoming_page_references.visible_to(current_user)
    @mentioning_attributes = Attribute.where(
      attribute_field_id: @references.map(&:attribute_field_id),
      entity_id: @references.map(&:referencing_page_id)
    )
  end

  def new
    @content = content_type_from_controller(self.class)
      .new(user: current_user)
      .tap { |content| 
        content.name        = "New #{content.class.name}"
        content.universe_id = @universe_scope.try(:id) if content.respond_to?(:universe_id)
      }

    current_users_categories_and_fields = @content.class.attribute_categories(current_user)
    if current_users_categories_and_fields.empty?
      content_type_from_controller(self.class).create_default_attribute_categories(current_user)
      current_users_categories_and_fields = @content.class.attribute_categories(current_user)
    end

    if user_signed_in? && current_user.can_create?(@content.class) \
      || PermissionService.user_has_active_promotion_for_this_content_type(user: current_user, content_type: @content.class.name)

      # Users creating Premium pages without Premium of their own can only do so in a
      # Premium universe they contribute to, so put the page in one of those.
      allowed_universe_ids = PermissionService.universe_ids_allowed_for_new_page(user: current_user, content_type: @content.class)
      unless allowed_universe_ids.nil?
        @content.universe_id = allowed_universe_ids.include?(@content.universe_id) ? @content.universe_id : allowed_universe_ids.first
        if @content.universe_id.nil?
          return redirect_to(subscription_path, notice: "#{@content.class.name.pluralize} require a Premium subscription to create.")
        end
      end

      if params.key?(:document_entity)
        entity = DocumentEntity.find_by(id: params.fetch(:document_entity).to_i)
        if entity.document_owner == current_user
          # Link the new page to the document entity
          @content.name = entity.text # cached name value
          @content.document_entity_id = entity.id
          
          # Since we're creating a new page here, we need to make sure we save it before requesting
          # a name field, since they're keyed off content IDs (and we don't have an ID before saving).
          @content.save!

          # Update the actual AttributeField's value for this page's name also
          @content.set_name_field_value(entity.text)
        end
      end

      @content.save!

      # If the user doesn't have this content type enabled, go ahead and automatically enable it for them
      current_user.user_content_type_activators.find_or_create_by(content_type: @content.class.name)

      return redirect_to edit_polymorphic_path(@content)
    else
      return redirect_to(subscription_path, notice: "#{@content.class.name.pluralize} require a Premium subscription to create.")
    end
  end

  def edit
    content_type_class = content_type_from_controller(self.class)
    eager_load_associations = [:user, :page_tags, :image_uploads, :basil_commissions]
    eager_load_associations << :universe if content_type_class.reflect_on_association(:universe)
    @content = content_type_class
      .includes(eager_load_associations)
      .find_by(id: params[:id])
    if @content.nil?
      return redirect_to(root_path,
        notice: "Either this #{content_type_class.name.downcase} doesn't exist, or you don't have access to view it."
      )
    end

    @serialized_content = ContentSerializer.new(@content, viewing_user: current_user)
    @suggested_page_tags = (
      current_user.page_tags.where(page_type: content_type_class.name).pluck(:tag) +
        PageTagService.suggested_tags_for(content_type_class.name)
      ).uniq - @serialized_content.page_tags

    unless @content.updatable_by? current_user
      return redirect_to @content, notice: t(:no_do_permission)
    end

    @basil_images       = BasilCommission.where(entity: @content)
                                         .where.not(saved_at: nil)

    respond_to do |format|
      format.html { render 'content/edit', locals: { content: @content } }
      format.json { render json: @content }
    end
  end

  def create
    content_type = content_type_from_controller(self.class)
    initialize_object

    unless current_user.can_create?(content_type) \
      || PermissionService.user_has_active_promotion_for_this_content_type(user: current_user, content_type: content_type.name)
      
      return redirect_back(fallback_location: root_path, notice: "Creating this type of page requires an active Premium subscription.")
    end

    allowed_universe_ids = PermissionService.universe_ids_allowed_for_new_page(user: current_user, content_type: content_type)
    if allowed_universe_ids && !allowed_universe_ids.include?(@content.universe_id)
      return redirect_back(fallback_location: root_path, notice: shared_universe_only_notice(content_type))
    end

    # Default names to untitled until one has been set
    unless [AttributeCategory, AttributeField, Attribute].map(&:name).include?(@content.class.name)
      @content.name ||= "Untitled #{content_type.name.downcase}"
    end

    # Default owner to the current user
    @content.user_id ||= current_user.id

    if @content.save
      cache_params = {}
      cache_params[:name]     = @content.name_field_value unless [AttributeCategory, AttributeField].include?(@content.class)
      cache_params[:universe] = @content.universe_field_value if self.respond_to?(:universe_id)
      @content.update(cache_params) if cache_params.any?

      if params.key? 'image_uploads'
        upload_files params['image_uploads'], content_type.name, @content.id
      end

      @content.update_tags(params.dig(:field, :value).to_s) if @content.respond_to?(:update_tags)

      if content_params.key?('document_entity_id')
        document_entity = DocumentEntity.find_by(id: content_params['document_entity_id'].to_i)
        if document_entity.document_owner == current_user
          document_entity.update(entity_id: @content.reload.id)
        end
      end

      # If the user doesn't have this content type enabled, go ahead and automatically enable it for them
      current_user.user_content_type_activators.find_or_create_by(content_type: content_type.name)

      successful_response(content_creation_redirect_url, t(:create_success, model_name: @content.try(:name).presence || humanized_model_name))
    else
      # Pages have no form of their own to send people back to, so return them to wherever they came from
      respond_to do |format|
        format.html { redirect_back(fallback_location: root_path, alert: "Unable to save page. Error code: " + @content.errors.to_json.to_s) }
        format.json { render json: @content.errors, status: :unprocessable_entity }
      end
    end
  end

  def update
    # TODO: most things are stripped out now that we're using per-field updates, so we should
    # audit what's left of this function and what needs to stay
    content_type = content_type_from_controller(self.class)
    @content = content_type.with_deleted.find(params[:id])

    unless @content.updatable_by?(current_user)
      flash[:notice] = "You don't have permission to edit that!"
      return redirect_back fallback_location: @content
    end

    if params.key?('image_uploads')
      upload_files(params['image_uploads'], content_type.name, @content.id)
    end

    # The gallery's no-JavaScript form posts its files as nested image fields.
    # Store them through ImageUploadService like every other upload.
    nested_files = nested_gallery_files(params[content_type.name.downcase])
    upload_files(nested_files, content_type.name, @content.id) if nested_files.any?

    if @content.is_a?(Universe) && params.key?('contributors') && @content.user == current_user
      params[:contributors][:email].reject(&:blank?).each do |email|
        ContributorService.invite_contributor_to_universe(universe: @content, email: email.downcase)
      end
    end

    if @content.user == current_user && content_params.key?(:universe_id) \
      && !PermissionService.user_can_move_page_to_universe?(user: current_user, content: @content, universe_id: content_params[:universe_id])
      flash[:notice] = shared_universe_only_notice(content_type)
      return redirect_back fallback_location: @content
    end

    if @content.user == current_user
      # todo this needs some extra validation probably to ensure each attribute is one associated with this page
      update_success = @content.reload.update(content_params)
    else
      # Exclude fields only the real owner can edit
      #todo move field list somewhere when it grows
      update_success = @content.update(content_params.except(:universe_id, :deleted_at))
    end

    cache_params = {}
    # TODO strip relevant logic out to AttributeCategory#update and Attribute#update so we don't need this weird branch
    cache_params[:name]     = @content.name_field_value unless [AttributeCategory, Attribute].include?(@content.class)
    cache_params[:universe] = @content.universe_field_value if self.respond_to?(:universe_id)
    @content.update(cache_params) if cache_params.any? && update_success

    if update_success
      successful_response(@content, t(:update_success, model_name: @content.try(:name).presence || humanized_model_name))
    else
      failed_update_response
    end
  end

  def toggle_favorite
    content_type = content_type_from_controller(self.class)
    @content = content_type.with_deleted.find(params[:id])

    unless @content.updatable_by?(current_user)
      flash[:notice] = "You don't have permission to edit that!"
      return redirect_back fallback_location: @content
    end

    @content.update!(favorite: !@content.favorite)
  end

  def toggle_archive
    content_type = content_type_from_controller(self.class)
    @content = content_type.with_deleted.find(params[:id])

    unless @content.updatable_by?(current_user)
      respond_to do |format|
        format.html do
          flash[:notice] = "You don't have permission to edit that!"
          redirect_back fallback_location: @content
        end
        format.json { render json: { success: false, error: "Permission denied" }, status: :forbidden }
      end
      return
    end

    verb = @content.archived? ? "unarchived" : "archived"
    success = @content.archived? ? @content.unarchive! : @content.archive!

    respond_to do |format|
      if success
        format.html do
          if verb == "archived"
            redirect_to '/data/archive', notice: "This page has been archived."
          else
            redirect_to @content, notice: "This page has been unarchived."
          end
        end
        format.json { render json: { success: true, archived: @content.archived?, verb: verb } }
      else
        format.html { redirect_back(fallback_location: root_path, notice: "Something went wrong while attempting to archive that page.") }
        format.json { render json: { success: false, error: "Failed to #{verb}" }, status: :unprocessable_entity }
      end
    end
  end

  def changelog
    content_type = content_type_from_controller(self.class)
    return redirect_to root_path unless valid_content_types.include?(content_type.name)
    @content = content_type.find_by(id: params[:id])
    return redirect_to(root_path, notice: "You don't have permission to view that content.") if @content.nil?
    @serialized_content = ContentSerializer.new(@content, viewing_user: current_user)
    return redirect_to(root_path, notice: "You don't have permission to view that content.") unless @content.updatable_by?(current_user)

    # Generate changelog statistics and data
    @stats = ChangelogStatsService.new(@content)
    @change_intensity = @stats.change_intensity_by_week
    
    # Get paginated change events first, then group them
    page = params[:page] || 1
    per_page = 50 # 50 change events per page
    
    # Get the base query for change events (without the .last() limit)
    change_events_query = ContentChangeEvent.where(
      content_id: Attribute.where(
        entity_type: @content.class.name,
        entity_id: @content.id
      ),
      content_type: "Attribute"
    ).or(ContentChangeEvent.where(
      content_id: @content.id,
      content_type: @content.class.name,
      action: ContentChangeEvent::IMAGE_ACTIONS
    )).includes(:user).order('created_at DESC')
    
    @paginated_events = change_events_query.paginate(page: page, per_page: per_page)
    @grouped_changes = group_events_by_date(@paginated_events)

    if user_signed_in?
      @navbar_actions << {
        label: @serialized_content.name,
        href: main_app.polymorphic_path(@content)
      }

      @navbar_actions << {
        label: 'Changelog',
        href: send("changelog_#{content_type.name.downcase}_path", @content)
      }
    end
  end

  def upload_files image_uploads_list, content_type, content_id
    content = content_type.to_s.safe_constantize&.find_by(id: content_id)
    return if content.nil?

    upload_errors = upload_gallery_images(content, image_uploads_list)

    if upload_errors.any? { |error| error.include?('upload bandwidth') }
      upload_errors << "<a href='#{subscription_path}' class='btn white black-text center-align'>Get more</a>"
    end

    flash[:alert] = upload_errors.map { |p| "<p>#{p}</p>" }.join if upload_errors.any?
  end

  def destroy
    content_type = content_type_from_controller(self.class)
    @content = content_type.find_by(id: params[:id])

    # Already deleted (e.g. a double-tapped delete button or a stale tab) or never existed
    if @content.nil?
      index_path = send("#{content_type.name.underscore.pluralize}_path")
      return successful_response(index_path, "That page doesn't exist or has already been deleted.")
    end

    unless current_user.can_delete?(@content)
      return redirect_back fallback_location: @content, notice: "You don't have permission to do that!"
    end

    cached_page_name = @content.try(:name)
    @content.destroy

    successful_response(content_deletion_redirect_url, t(:delete_success, model_name: cached_page_name.presence || humanized_model_name))
  end

  # List all recently-deleted content
  def deleted
    @maximum_recovery_time = current_user.on_premium_plan? ? 7.days : 48.hours

    @content_pages = {}
    @activated_content_types.each do |content_type|
      @content_pages[content_type] = content_type.constantize
        .with_deleted
        .where('deleted_at > ?', @maximum_recovery_time.ago)
        .where(user_id: current_user.id)
    end
    @content_pages["Document"] = current_user.documents
      .with_deleted
      .where('documents.deleted_at > ?', @maximum_recovery_time.ago)
      .includes(:user)

    # Override controller
    @sidenav_expansion = 'my account'
  end

  def attributes
    @attribute_categories = @content_type_class
      .attribute_categories(current_user, show_hidden: true)
      .shown_on_template_editor
      .order(:position)

    @dummy_model = @content_type_class.new
  end
  
  def export_template
    service = TemplateExportService.new(current_user, @content_type)
    
    case params[:format]
    when 'yml', 'yaml'
      send_data service.export_as_yaml, 
                filename: "#{@content_type}_template.yml", 
                type: 'text/plain'
    when 'md', 'markdown'
      send_data service.export_as_markdown,
                filename: "#{@content_type}_template.md", 
                type: 'text/plain'
    when 'json'
      send_data service.export_as_json,
                filename: "#{@content_type}_template.json", 
                type: 'application/json'
    when 'csv'
      send_data service.export_as_csv,
                filename: "#{@content_type}_template.csv", 
                type: 'text/csv'
    else
      redirect_back fallback_location: root_path, alert: 'Invalid export format'
    end
  end
  
  def reset_template
    service = TemplateResetService.new(current_user, @content_type)
    
    if params[:confirm] == 'true'
      result = service.reset_template!
      
      respond_to do |format|
        format.json do
          if result[:success]
            render json: {
              success: true,
              message: result[:message]
            }, status: :ok
          else
            render json: {
              success: false,
              error: result[:error]
            }, status: :unprocessable_entity
          end
        end
      end
    else
      # Return analysis for confirmation
      analysis = service.analyze_reset_impact
      render json: analysis, status: :ok
    end
  end

  def toggle_image_pin
    # Note: Authentication is handled by before_action :authenticate_user! in the controller

    # Find the image based on type and ID
    if params[:image_type] == 'image_upload'
      @image = ImageUpload.find_by(id: params[:image_id])
    elsif params[:image_type] == 'basil_commission'
      @image = BasilCommission.find_by(id: params[:image_id])
    else
      return render json: { error: 'Invalid image type' }, status: 400
    end
    
    # Ensure the image exists and the user has permission to modify it
    if @image.nil?
      return render json: { error: 'Image not found' }, status: 404
    end
    
    # Check permissions
    content = params[:image_type] == 'image_upload' ?
      @image.content :
      @image.entity

    # Check if content exists (important for orphaned Basil images)
    if content.nil?
      return render json: { error: 'Content not found for this image' }, status: 422
    end

    # Anyone who can edit the page can choose its cover image
    unless ContentImageAuthorization.can_manage?(current_user, content)
      return render json: { error: 'Unauthorized' }, status: 403
    end

    preset = params[:preset].presence
    if preset && !ImagePresets.valid?(preset)
      return render json: { error: 'Unknown shape' }, status: 400
    end

    result = ContentCoverService.toggle!(@image, preset: preset)
    new_pin_status = result.pinned

    cover_change = preset ? { "cover:#{preset}" => [!result.active, result.active] } : { 'cover' => [!new_pin_status, new_pin_status] }
    GalleryActivity.record!(content, user: current_user, action: :cover_changed, image: @image, changes: cover_change)

    content.clear_cover_image_cache if content.respond_to?(:clear_cover_image_cache)
    
    # Return the updated status (use new_pin_status since update_column might not refresh the object)
    render json: {
      id:        @image.id,
      type:      params[:image_type],
      dom_id:    ContentImage.wrap(@image).dom_id,
      pinned:    new_pin_status,
      preset:    result.preset,
      active:    result.active,
      cover_for: result.cover_for
    }
  end

  def api_sort
    sort_params = params.permit(:content_id, :intended_position, :sortable_class)
    sortable_class = sort_params[:sortable_class].constantize # todo audit
    return unless sortable_class

    content = sortable_class.find_by(id: sort_params[:content_id].to_i)
    return unless content.present?
    return unless content.user_id == current_user.id
    return unless content.respond_to?(:position)

    # Ugh not another one of these backfills
    # todo remove this necessity
    if content.position.nil?
      if content.is_a?(AttributeCategory)
        content.backfill_categories_ordering!
      elsif content.is_a?(AttributeField)
        content.attribute_category.backfill_fields_ordering!
      else
        raise "Attempting to backfill ordering for a new class: #{content.class.name}"
      end
    end

    content.reload
    if content.insert_at(1 + sort_params[:intended_position].to_i)
      render json: 200
    else
      render json: 500
    end
  end

  # Content update for link-type fields
  def link_field_update
    @attribute_field = AttributeField.find_by(id: params[:field_id].to_i)
    linked_pages = if params.key?(:attribute_field)
      params.require(:attribute_field).fetch('linked_pages', [])
    else
      []
    end
    attribute_value = save_attribute_value!(linked_pages)

    # Make sure we create references from the entity to the linked pages
    referencing_page = @entity

    # TODO: move this into a link mention update job
    valid_reference_ids = []
    referenced_page_codes = JSON.parse(attribute_value.value)

    # Preload existing references to avoid N+1 queries in the loop
    existing_references = referencing_page.outgoing_page_references
      .where(attribute_field_id: @attribute_field.id, reference_type: 'linked')
      .index_by { |ref| "#{ref.referenced_page_type}-#{ref.referenced_page_id}" }

    referenced_page_codes.each do |page_code|
      page_type, page_id = page_code.split('-')

      reference = existing_references[page_code] || referencing_page.outgoing_page_references.build(
        referenced_page_type: page_type,
        referenced_page_id: page_id,
        attribute_field_id: @attribute_field.id,
        reference_type: 'linked'
      )
      reference.cached_relation_title = @attribute_field.label
      reference.save!

      valid_reference_ids << reference.id
    end

    # Delete all other references still attached to this field, but not present in this request
    referencing_page.outgoing_page_references
      .where(attribute_field_id: @attribute_field.id)
      .where.not(id: valid_reference_ids)
      .delete_all
  end

  # Content update for name fields
  def name_field_update
    @attribute_field = AttributeField.find_by(id: params[:field_id].to_i)
    attribute_value = save_attribute_value!(field_params.fetch('value', ''))

    # We also need to update the cached `name` field on the content page itself
    @entity.update(name: field_params.fetch('value', ''))

    render json: attribute_value.to_json, status: 200
  end

  # Content update for text_area fields
  def text_field_update
    text = field_params.fetch('value', '')
    @attribute_field = AttributeField.find_by(id: params[:field_id].to_i)
    attribute_value = save_attribute_value!(text)

    begin
      UpdateTextAttributeReferencesJob.perform_later(attribute_value.id)
    rescue RedisClient::CannotConnectError, Redis::CannotConnectError => e
      Rails.logger.error "[Mentions] Redis unavailable - mention jobs not enqueued for Attribute##{attribute_value.id}: #{e.message}"
    end

    respond_to do |format|
      format.html { redirect_back(fallback_location: root_path, notice: "#{attribute_value.entity.name}'s #{@attribute_field.label.downcase} updated!") }
      format.json { render json: attribute_value.to_json, status: 200 }
    end
  end

  def tags_field_update
    @attribute_field = AttributeField.find_by(id: params[:field_id].to_i)
    attribute_value = save_attribute_value!(field_params.fetch('value', ''))

    # Create the actual page_tag models too
    @content = @entity
    @content.update_tags(field_params.fetch('value', ''))

    respond_to do |format|
      format.html { redirect_back(fallback_location: root_path, notice: "#{attribute_value.entity.name}'s #{@attribute_field.label.downcase} updated!") }
      format.json { render json: attribute_value.to_json, status: 200 }
    end
  end

  def universe_field_update
    @attribute_field = AttributeField.find_by(id: params[:field_id].to_i)
    new_universe_id = field_params.fetch('value', nil).to_i
    new_universe_id = nil if new_universe_id == 0

    unless PermissionService.user_can_move_page_to_universe?(user: current_user, content: @entity, universe_id: new_universe_id)
      return render json: { error: shared_universe_only_notice(@entity.class) }, status: :forbidden
    end

    attribute_value = save_attribute_value!(new_universe_id)

    @entity.update!(universe_id: attribute_value.value)

    render json: attribute_value.to_json, status: 200
  end

  private

  # What a content index lists: the user's own live pages of this type, plus
  # collaborators' pages in universes the user contributes to, scoped to the
  # selected universe. Pages without a name can't be shown or linked, so skip them.
  def content_index_scope(klass)
    live    = klass.where(deleted_at: nil, archived_at: nil).where.not(name: nil)
    scoped  = ->(relation) { @universe_scope && klass != Universe ? relation.where(universe_id: @universe_scope.id) : relation }

    pages = scoped.call(live.where(user_id: current_user.id))

    contributable_ids = current_user.contributable_universe_ids
    if contributable_ids.any?
      shared = klass == Universe ? live.where(id: contributable_ids) : live.where(universe_id: contributable_ids)
      pages  = pages.or(scoped.call(shared.where.not(user_id: current_user.id)))
    end

    pages
  end


  # Field updates say which page they're for in their params, so check it before writing anything.
  # Moving a page is only for its owner, and only into a universe they can use.
  def require_field_update_permission
    return deny_field_update unless @entity&.updatable_by?(current_user)

    is_universe_update = action_name == 'universe_field_update'
    return unless is_universe_update || AttributeField.find_by(id: params[:field_id].to_i)&.field_type == 'universe'

    can_move = @entity.user_id == current_user.id && @entity.try(:can_move_to_universe?, params.dig(:field, :value))
    deny_field_update unless is_universe_update && can_move
  end

  def deny_field_update
    respond_to do |format|
      format.html { redirect_back fallback_location: root_path, notice: "You don't have permission to edit that!" }
      format.any  { render json: { error: "You don't have permission to edit that!" }, status: :forbidden }
    end
  end

  # Finds or creates the Attribute for @attribute_field on the current entity and saves `value` to it.
  # Concurrent autosaves on a field with no value yet can both miss the existing-row lookup and try to
  # create it. The loser fails either the uniqueness validation or, if both passed validation at once,
  # the unique index on live attributes; either way we retry once and update the winner's row.
  def save_attribute_value!(value)
    retried = false
    begin
      attribute_value = @attribute_field.attribute_values.find_or_initialize_by(
        entity_params.merge(attribute_field_id: @attribute_field.id)
      )
      attribute_value.user_id ||= current_user.id
      attribute_value.value = value
      attribute_value.save!
      attribute_value
    rescue ActiveRecord::RecordInvalid => e
      raise if retried || !attribute_value.new_record? || !e.record.errors.of_kind?(:attribute_field_id, :taken)
      retried = true
      retry
    rescue ActiveRecord::RecordNotUnique
      raise if retried || !attribute_value.new_record?
      retried = true
      retry
    end
  end

  def group_events_by_date(events)
    # Group events by date for timeline display
    grouped = events.group_by { |event| event.created_at.to_date }
    
    grouped.map do |date, date_events|
      {
        date: date,
        events: date_events,
        total_field_changes: date_events.sum(&:change_count),
        users: date_events.map(&:user).compact.uniq
      }
    end.sort_by { |group| group[:date] }.reverse
  end

  def render_json(content)
    render json: JSON.pretty_generate({
      name: content.try(:name),
      description: content.try(:description),
      universe: content.universe_id.nil? ? nil : {
        id: content.universe_id,
        name: content.universe.try(:name)
      },
      categories: Hash[content.class.attribute_categories(content.user).map { |category|
        [category.name, category.attribute_fields.map { |field|
          Hash[field.label, {
            id: field.name,
            value: field.attribute_values.find_by(
              entity_type: content.page_type,
              entity_id:   content.id
            ).try(:value) || ""
          }]
        }]
      }]
    })
  end

  def valid_content_types
    Rails.application.config.content_type_names[:all]
  end

  def initialize_object
    content_type = content_type_from_controller(self.class)
    @content = content_type.new(content_params).tap do |c|
      c.user_id = current_user.id
    end
  end

  def content_params
    content_class = content_type_from_controller(self.class)
      .name
      .downcase
      .to_sym

    params.require(content_class).except(:page_tags, :_destroy, :user_id).permit(
      content_param_list + [
        :deleted_at,
        :document_entity_id
      ]
    )
  end

  def entity_params
    params.require(:entity).permit(:entity_id, :entity_type)
  end

  def field_params
    params.require(:field).permit(:name, :value)
  end

  def content_deletion_redirect_url
    send("#{@content.class.name.underscore.pluralize}_path")
  end

  def content_creation_redirect_url
    local_return_path(params[:redirect_override]) || @content
  end

  def content_symbol
    content_type_from_controller(self.class).to_s.downcase.to_sym
  end

  def successful_response(url, notice)
    respond_to do |format|
      format.html {
        override = params[:override]
        override_path = local_return_path(override[:redirect_path]) if override.respond_to?(:key?)
        redirect_to override_path || url, notice: notice
      }
      format.json { render json: @content || {}, status: :ok }
    end
  end

  # Re-rendering the edit page here would 500: it needs everything #edit sets up first. Send HTML
  # requests back to the page with the reason instead (e.g. making a page public before the owner
  # has confirmed their email address).
  def failed_update_response
    respond_to do |format|
      format.html do
        fallback = polymorphic_path(@content, action: :edit) rescue root_path
        message  = @content.errors.full_messages.to_sentence.presence || 'Unable to save page.'
        redirect_back fallback_location: fallback, alert: message
      end
      format.json { render json: @content.errors, status: :unprocessable_entity }
    end
  end

  def failed_response(action, status, notice=nil)
    flash.now[:notice] = notice if notice
    respond_to do |format|
      format.html { render action: action, notice: notice }
      format.json { render json: @content.errors, status: status }
    end
  end

  def humanized_model_name
    content_type_from_controller(self.class).model_name.human
  end

  def set_attributes_content_type
    @content_type = params[:content_type]
    # todo make this a before_action load_content_type
    unless valid_content_types.map(&:downcase).include?(@content_type)
      raise "Invalid content type on attributes customization page: #{@content_type}"
    end
    @content_type_class = @content_type.titleize.constantize
  end

  def set_navbar_color
    content_type = @content_type_class || content_type_from_controller(self.class)
    @navbar_color = content_type.try(:hex_color) || '#2196F3'
  end

  def shared_universe_only_notice(content_type)
    "Without a Premium subscription, #{content_type.name.downcase.pluralize} can only be created in Premium universes you contribute to."
  end

  def set_entity
    entity_page_type = entity_params.fetch(:entity_type)
    entity_page_id   = entity_params.fetch(:entity_id)
    
    return unless valid_content_types.include?(entity_page_type)
    @entity = entity_page_type.constantize.find_by(id: entity_page_id)    
  end

  # For showing a specific piece of content
  def set_navbar_actions
    content_type = @content_type_class || content_type_from_controller(self.class)
    @navbar_actions = []

    return if [AttributeCategory, AttributeField].include?(content_type)
    
  end

  def set_sidenav_expansion
    @sidenav_expansion = 'worldbuilding'
  end
end