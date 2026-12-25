class AttributeFieldsController < ContentController
  before_action :authenticate_user!
  before_action :set_attribute_field, only: [:update, :edit, :destroy]

  def create
    attributes = content_params
    # A stale category ID must never create or retag a category based on the field label.
    category = current_user.attribute_categories.find_by(id: attributes[:attribute_category_id])
    return invalid_category unless category&.entity_class

    @attribute_field = current_user.attribute_fields.find_or_initialize_by(attributes.except(:field_options))
    @attribute_field.attribute_category = category
    @attribute_field.field_options = attributes.fetch(:field_options, {})
    @attribute_field.migrated_from_legacy = true

    if @attribute_field.save
      successful_response(@attribute_field, "Nifty new #{@attribute_field.label} field created!")
    else
      failed_response('create', :unprocessable_entity, @attribute_field.errors.full_messages.to_sentence)
    end
  end

  def destroy
    unless @attribute_field.deletable_by?(current_user)
      respond_to do |format|
        format.html { redirect_back fallback_location: root_path, alert: "You don't have permission to delete that!" }
        format.json { render json: { success: false, error: "You don't have permission to delete that!" }, status: :forbidden }
      end
      return
    end

    # Store references before deletion
    field_label = @attribute_field.label
    related_category = @attribute_field.attribute_category
    
    # Delete the field
    @attribute_field.destroy
    
    # If the related category is now empty, delete it as well
    if related_category.attribute_fields.empty?
      related_category.destroy
    end
    
    # Respond with success
    respond_to do |format|
      format.html { 
        redirect_to attribute_customization_tailwind_path(content_type: related_category.entity_type), 
                   notice: "#{field_label} field deleted successfully" 
      }
      format.json { 
        render json: { 
          success: true, 
          message: "#{field_label} field deleted successfully",
          deleted_field_id: params[:id]
        }, status: :ok 
      }
    end
  end

  def edit
    unless @attribute_field.readable_by?(current_user)
      render json: { error: "You don't have permission to edit that!" }, status: :forbidden
      return
    end
    
    content_type_class = @attribute_field.attribute_category&.entity_class
    return render plain: INVALID_CATEGORY, status: :unprocessable_entity unless content_type_class
    render partial: 'content/attributes/tailwind/field_config', locals: { 
      field: @attribute_field,
      content_type_class: content_type_class,
      content_type: @attribute_field.attribute_category.entity_type.downcase
    }
  end

  def update
    unless @attribute_field.updatable_by?(current_user)
      flash[:notice] = "You don't have permission to edit that!"
      return redirect_back fallback_location: root_path
    end

    cleaned_params = content_params
    category_id = cleaned_params.fetch(:attribute_category_id, @attribute_field.attribute_category_id)
    category = current_user.attribute_categories.find_by(id: category_id)
    return invalid_category unless category&.entity_class

    # Track what actually changed
    original_hidden = @attribute_field.hidden
    original_position = @attribute_field.position
    
    if @attribute_field.update(cleaned_params.merge(attribute_category: category, migrated_from_legacy: true))
      @content = @attribute_field
      
      # Generate specific message based on what was actually updated
      message = if @attribute_field.hidden != original_hidden
        if @attribute_field.hidden?
          "#{@attribute_field.label} field is now hidden"
        else
          "#{@attribute_field.label} field is now visible"
        end
      elsif @attribute_field.position != original_position
        "#{@attribute_field.label} field moved to position #{@attribute_field.position}"
      else
        "#{@attribute_field.label} field saved successfully!"
      end
      
      successful_response(@attribute_field, message)
    else
      failed_response(
        'edit', 
        :unprocessable_entity, 
        "Unable to save page. Error code: " + @attribute_field.errors.to_json
      )
    end
  end

  def sort
    content_id = params[:content_id]
    intended_position = params[:intended_position].to_i
    attribute_category_id = params[:attribute_category_id]
    
    field = current_user.attribute_fields.find_by(id: content_id)
    
    unless field
      render json: { error: "Field not found" }, status: :not_found
      return
    end
    
    unless field.updatable_by?(current_user)
      render json: { error: "You don't have permission to reorder that field" }, status: :forbidden
      return
    end
    
    # If moving to a different category, update the category first
    if attribute_category_id && field.attribute_category_id.to_s != attribute_category_id.to_s
      new_category = current_user.attribute_categories.find_by(id: attribute_category_id)
      return invalid_category unless new_category&.entity_class

      field.update(attribute_category: new_category)
    end
    
    # Use acts_as_list to move to the intended position within the category
    field.insert_at(intended_position + 1) # acts_as_list is 1-indexed
    
    render json: { 
      success: true, 
      message: "#{field.label} field moved to position #{intended_position + 1}",
      field: {
        id: field.id,
        position: field.position,
        label: field.label,
        attribute_category_id: field.attribute_category_id
      }
    }, status: :ok
  end

  def suggest
    entity_type = params.fetch(:content_type, '').downcase
    category = params.fetch(:category, '')
    
    suggestions = AttributeFieldSuggestion.where(
      entity_type: entity_type,
      category_label: category
    ).where.not(suggestion: [nil, ""]).order('weight desc').limit(
      AttributeFieldSuggestion::SUGGESTIONS_RESULT_COUNT
    ).pluck(:suggestion).uniq

    if suggestions.empty?
      CacheMostUsedAttributeFieldsJob.perform_later(entity_type, category)
    end

    render json: suggestions
  end

  private

  INVALID_CATEGORY = 'This category is unavailable. Refresh the template and choose a category.'

  def invalid_category
    failed_response(action_name, :unprocessable_entity, INVALID_CATEGORY)
  end

  def successful_response(record, notice)
    respond_to do |format|
      format.html { 
        redirect_to attribute_customization_tailwind_path(content_type: record.attribute_category.entity_type), notice: notice 
      }
      format.json { 
        # Get the content type class for the partial
        content_type_class = record.attribute_category.entity_class
        
        # Create a temporary HTML response context to render the partial
        field_html = nil
        begin
          # Force the lookup context to use HTML templates
          old_formats = lookup_context.formats
          lookup_context.formats = [:html]
          
          field_html = render_to_string(
            partial: 'content/attributes/tailwind/field_item',
            locals: {
              field: record,
              content_type_class: content_type_class,
              content_type: record.attribute_category.entity_type.downcase
            }
          )
        ensure
          # Restore original formats
          lookup_context.formats = old_formats
        end
        
        response_data = { 
          success: true, 
          message: notice, 
          field: {
            id: record.id,
            hidden: record.hidden,
            label: record.label,
            field_type: record.field_type,
            attribute_category_id: record.attribute_category_id,
            position: record.position
          },
          html: field_html
        }
        render json: response_data, status: :ok 
      }
    end
  end

  def failed_response(action, status, message)
    respond_to do |format|
      format.html { redirect_back fallback_location: root_path, alert: message }
      format.json { render json: { success: false, error: message }, status: status }
    end
  end

  def content_params
    permitted = params.require(:attribute_field).permit(content_param_list)

    options = permitted[:field_options]
    options[:linkable_types] = options[:linkable_types].reject(&:blank?) if options && options[:linkable_types]

    permitted
  end

  def attribute_field_params
    params.require(:attribute_field).permit(:id, :label, field_options: {})
  end

  def content_param_list
    [
      :field_type, # name is derived from the label (AttributeField#ensure_name)
      :label, :description,
      :attribute_category_id,
      :hidden, :position,
      field_options: [
        :display_style,
        :input_size,
        linkable_types: []
      ]
    ]
  end

  private

  def set_attribute_field
    @attribute_field = current_user.attribute_fields.find_by(params.permit(:id))
    return if @attribute_field.present?

    # Someone else's field, or one that's gone. Rendering here stops the action.
    render json: { error: "That field doesn't exist, or isn't yours." }, status: :not_found
  end
end
