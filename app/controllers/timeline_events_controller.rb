class TimelineEventsController < ApplicationController
  # reorder answers signed out requests itself, in the JSON its caller expects
  before_action :authenticate_user!, except: [:reorder]
  before_action :set_timeline_event, except: [:create, :reorder]
  before_action :require_event_edit_permission, except: [:create, :reorder]

  # POST /timeline_events
  def create
    raise "No Access: (signed in: #{user_signed_in?})" unless user_signed_in? && current_user.timelines.pluck(:id).include?(timeline_event_params.fetch('timeline_id').to_i)

    @timeline_event = TimelineEvent.new(timeline_event_params)

    if @timeline_event.save
      @timeline_event.reload

      # Render the event card partial as HTML for client-side injection
      html = render_to_string(
        partial: 'timeline_events/event_card',
        locals: {
          event: @timeline_event,
          timeline: @timeline_event.timeline,
          index: @timeline_event.timeline.timeline_events.count - 1
        },
        formats: [:html]
      )

      render json: {
        status: 'success',
        id: @timeline_event.id,
        html: html
      }
    else
      raise "Failed to create TimelineEvent"
    end
  end

  # PATCH/PUT /timeline_events/1
  def update
    # timeline_id is only for create, so an event can't be moved onto someone else's timeline
    if @timeline_event.update(timeline_event_params.except(:timeline_id))
      respond_to do |format|
        format.html { redirect_to edit_timeline_path(@timeline_event.timeline), notice: 'Timeline event was successfully updated.' }
        format.json { render json: { status: 'success', message: 'Timeline event updated successfully' } }
        format.js   { render json: { status: 'success', message: 'Timeline event updated successfully' } }
      end
    else
      respond_to do |format|
        format.html { redirect_to edit_timeline_path(@timeline_event.timeline), alert: 'Failed to update timeline event' }
        format.json { render json: { status: 'error', message: 'Failed to update timeline event', errors: @timeline_event.errors.full_messages }, status: :unprocessable_entity }
        format.js   { render json: { status: 'error', message: 'Failed to update timeline event', errors: @timeline_event.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  # DELETE /timeline_events/1
  def destroy
    timeline = @timeline_event.timeline
    @timeline_event.destroy
    redirect_to edit_timeline_path(timeline), notice: 'Timeline event was successfully removed.'
  end

  def link_entity
    # Linking a page shows its name and image on the timeline, so writers can only link pages they can read
    linked_page = linkable_page(timeline_event_entity_params[:entity_type], timeline_event_entity_params[:entity_id])
    unless linked_page&.readable_by?(current_user)
      return render json: {
        status: 'error',
        message: "You don't have permission to link that page."
      }, status: :forbidden
    end

    entity = @timeline_event.timeline_event_entities.find_or_create_by(entity: linked_page)
    
    if entity.persisted?
      # Reload the timeline event to get the latest linked content
      @timeline_event.reload
      
      render json: { 
        status: 'success', 
        message: 'Content linked successfully',
        html: render_to_string(
          partial: 'shared/timeline_event_linked_content',
          locals: { timeline_event: @timeline_event },
          formats: [:html]
        )
      }
    else
      render json: { 
        status: 'error', 
        message: 'Failed to link content',
        errors: entity.errors.full_messages 
      }, status: :unprocessable_entity
    end
  end

  def unlink_entity
    entity = @timeline_event.timeline_event_entities.find_by(id: params[:entity_id].to_i)
    
    if entity&.destroy
      # Reload the timeline event to get the latest linked content
      @timeline_event.reload
      
      render json: {
        status: 'success',
        message: 'Content unlinked successfully',
        html: render_to_string(
          partial: 'shared/timeline_event_linked_content',
          locals: { timeline_event: @timeline_event },
          formats: [:html]
        )
      }
    else
      render json: { 
        status: 'error', 
        message: 'Failed to unlink content' 
      }, status: :unprocessable_entity
    end
  end

  # Reorder endpoint (internal API). Accepts the full, authoritative ordering of
  # a timeline's events and rewrites every position in a single transaction.
  #
  # Both drag-and-drop and the move menu funnel through here. Rewriting the whole
  # sequence at once (rather than asking acts_as_list to shuffle one row at a
  # time) makes the operation idempotent and immune to the races that previously
  # left events with duplicate/garbled positions: whatever order the client
  # sends last simply wins, as a clean 1..N sequence.
  def reorder
    return render json: { error: 'Not authorized' }, status: :forbidden unless user_signed_in?

    timeline = current_user.timelines.find_by(id: params[:timeline_id])
    return render json: { error: 'Timeline not found' }, status: :not_found unless timeline

    ordered_ids = Array(params[:ordered_ids]).map(&:to_i)
    # An empty list means the client failed to read the event cards from the
    # DOM (or sent a malformed request). Applying it would be a silent no-op
    # that the client reports as "saved", so reject it loudly instead.
    if ordered_ids.empty?
      return render json: { status: 'error', message: 'No event ids provided' }, status: :unprocessable_entity
    end

    events_by_id = timeline.timeline_events.index_by(&:id)

    position = 0
    TimelineEvent.transaction do
      # Apply the client-provided order first.
      ordered_ids.each do |id|
        event = events_by_id.delete(id)
        next unless event

        position += 1
        # update_column writes the position directly, skipping acts_as_list's
        # shuffle callbacks (we are assigning the entire sequence ourselves).
        event.update_column(:position, position)
      end

      # Defensively place any events the client didn't mention after the rest,
      # preserving their existing order, so positions stay a clean 1..N.
      events_by_id.values.sort_by { |e| [e.position || Float::INFINITY, e.id] }.each do |event|
        position += 1
        event.update_column(:position, position)
      end

      # update_column skips callbacks, so give the events new sync versions for the mobile app
      SyncVersion.bump_all!(timeline.timeline_events)
      timeline.touch
    end

    render json: { status: 'success', message: 'New position saved' }
  end

  def add_tag
    tag_name = params[:tag_name]&.strip
    return render json: { error: 'Tag name is required' }, status: :bad_request if tag_name.blank?
    
    # Adding a tag that's already on the event is a no-op, not an error: the
    # editor adds tags optimistically and rolls the tag back out of the UI when
    # the server reports failure, so treating a duplicate as an error made
    # re-adding an existing tag look like tags weren't saving at all.
    existing_tag = @timeline_event.page_tags.find_by(tag: tag_name)
    if existing_tag
      return render json: {
        status: 'success',
        message: 'Tag already exists for this event',
        tag: {
          id: existing_tag.id,
          name: existing_tag.tag
        }
      }
    end
    
    # Create the tag
    tag = @timeline_event.page_tags.create(
      tag: tag_name,
      slug: PageTagService.slug_for(tag_name),
      user: current_user
    )
    
    if tag.persisted?
      render json: { 
        status: 'success', 
        message: 'Tag added successfully',
        tag: {
          id: tag.id,
          name: tag.tag
        }
      }
    else
      render json: { 
        status: 'error', 
        message: 'Failed to add tag',
        errors: tag.errors.full_messages 
      }, status: :unprocessable_entity
    end
  end

  def remove_tag
    tag_name = params[:tag_name]&.strip
    return render json: { error: 'Tag name is required' }, status: :bad_request if tag_name.blank?
    
    tag = @timeline_event.page_tags.find_by(tag: tag_name)
    
    if tag&.destroy
      render json: { 
        status: 'success', 
        message: 'Tag removed successfully' 
      }
    else
      render json: { 
        status: 'error', 
        message: 'Tag not found or failed to remove' 
      }, status: :unprocessable_entity
    end
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_timeline_event
    @timeline_event = TimelineEvent.find(params[:id])
  end

  def require_event_edit_permission
    render json: { error: 'Not authorized' }, status: :forbidden unless @timeline_event.can_be_modified_by?(current_user)
  end

  # Only allow a trusted parameter "white list" through.
  def timeline_event_params
    params.require(:timeline_event).permit(:time_label, :title, :description, :notes, :timeline_id, 
                                          :event_type, :importance_level, :end_time_label, :status, :private_notes)
  end

  def timeline_event_entity_params
    params.permit(:entity_type, :entity_id)
  end

  LINKABLE_EXTRA_TYPES = [Timeline.name, Document.name].freeze

  # The page a writer asked to link, or nil if the type isn't one that can be linked or the page doesn't exist
  def linkable_page(entity_type, entity_id)
    linkable_types = Rails.application.config.content_types[:all].map(&:name) + LINKABLE_EXTRA_TYPES
    return nil unless linkable_types.include?(entity_type)

    entity_type.constantize.find_by(id: entity_id)
  end
end
