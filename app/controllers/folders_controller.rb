class FoldersController < ApplicationController
  include FiltersByPageTags
  before_action :authenticate_user!
  before_action :set_folder,              only: [:show, :destroy, :update]
  before_action :verify_folder_ownership, only: [:show, :destroy, :update]
  before_action :set_sidenav_expansion,   only: [:show]

  def create
    folder = Folder.create(folder_params.merge({ user: current_user }))
    redirect_back(fallback_location: documents_path, notice: "Folder #{folder.title} created!")
  end

  def update
    @folder.update(folder_params)

    redirect_back(fallback_location: folder_path(@folder), notice: "Folder #{@folder.title} updated!")
  end

  def destroy
    # Store parent folder reference before deletion for redirect logic
    parent_folder_id = @folder.parent_folder_id
    redirect_destination = if parent_folder_id
                            folder_path(parent_folder_id)
                          else
                            documents_path
                          end
    
    # Relocate all documents to parent folder (or root if no parent)
    moved_documents = Document.with_deleted.where(folder_id: @folder.id).pluck(:id)
    Document.with_deleted.where(folder_id: @folder.id).update_all(folder_id: parent_folder_id)

    # Relocate all child folders to parent folder (or root if no parent)
    moved_folders = Folder.where(parent_folder_id: @folder.id).pluck(:id)
    Folder.where(parent_folder_id: @folder.id).update_all(parent_folder_id: parent_folder_id)

    # update_all skips callbacks, so the mobile app wouldn't see the moves otherwise
    SyncVersion.bump_all!(Document.with_deleted.where(id: moved_documents))
    SyncVersion.bump_all!(Folder.where(id: moved_folders))

    folder_name = @folder.title
    @folder.destroy!
    
    notice_message = if parent_folder_id
                      "Folder #{folder_name} deleted! All content moved to parent folder."
                    else
                      "Folder #{folder_name} deleted! All content moved to root."
                    end
    
    redirect_to(redirect_destination, notice: notice_message)
  end

  def show
    @page_title = @folder.title || 'Untitled folder'

    # Set up variables to match documents#index
    @recent_documents = current_user
      .linkable_documents.order('updated_at DESC')
      .includes([:user, :page_tags, :universe])
      .limit(10)

    # Get documents in this folder
    @documents = current_user
      .linkable_documents
      .includes([:user, :page_tags, :universe])
      .where(folder_id: @folder.id)

    # Apply sorting (same as documents#index)
    case params[:sort]
    when 'alphabetical'
      @documents = @documents.order(favorite: :desc, title: :asc)
    when 'word_count'
      @documents = @documents.order(favorite: :desc).order(Arel.sql('cached_word_count DESC NULLS LAST'))
    when 'created'
      @documents = @documents.order(favorite: :desc, created_at: :desc)
    else # default to 'updated' or no param
      @documents = @documents.order(favorite: :desc, updated_at: :desc)
    end

    # Get subfolders
    @folders = current_user
      .folders
      .where(context: 'Document', parent_folder_id: @folder.id)
      .order('title ASC')

    # Apply global search if query param is present
    if params[:q].present?
      search_query = "%#{params[:q]}%"
      @documents = @documents.where("title ILIKE ? OR body ILIKE ?", search_query, search_query)
      @folders = @folders.where("title ILIKE ?", search_query)
    end

    # Calculate frequent folders (top 5 by document count)
    @frequent_folders = current_user
      .folders
      .where(context: 'Document')
      .joins(:documents)
      .group('folders.id')
      .order('COUNT(documents.id) DESC')
      .limit(5)

    # Calculate writing streak using WordCountUpdate (same as documents#index)
    calculate_writing_streak_data

    # Recent activity for feed
    @recent_activity = current_user.linkable_documents
      .order('updated_at DESC')
      .limit(10)
      .select(:id, :title, :updated_at, :cached_word_count, :user_id)

    cache_linkable_content_for_each_content_type

    # Filter by favorites if requested
    if params.key?(:favorite_only)
      @documents = @documents.where(favorite: true)
    end

    # Handle universe filtering
    if @universe_scope
      @documents = @documents.where(universe: @universe_scope)
      @recent_documents = @recent_documents.where(universe: @universe_scope)
    elsif params[:universe_id].present?
      @documents = @documents.where(universe_id: params[:universe_id])
      @recent_documents = @recent_documents.where(universe_id: params[:universe_id])
    end

    @recent_documents = @recent_documents.limit(6)

    @documents = filter_by_page_tags(@documents, page_type: Document.name)
    @suggested_page_tags = (@page_tags.pluck(:tag) + PageTagService.suggested_tags_for('Document')).uniq

    # Store the current folder for use in the view
    @current_folder = @folder

    # Render the documents index view
    render 'documents/index'
  end

  private

  def calculate_writing_streak_data
    # Use user's timezone for date calculations
    user_today = current_user.current_date_in_time_zone

    # Today's word count (actual delta from yesterday)
    @words_written_today = WordCountUpdate.words_written_on_date(current_user, user_today)

    # This week's word count (actual delta from end of last week)
    @words_written_this_week = WordCountUpdate.words_written_in_range(
      current_user,
      user_today.beginning_of_week..user_today
    )
  end

  private

  def set_folder
    @folder = Folder.find_by(user: current_user, id: params.fetch(:id).to_i)

    # Someone else's folder, or one that's gone: a 404, not a 500.
    raise ActiveRecord::RecordNotFound, "No folder found with ID #{params.fetch(:id).to_i}" unless @folder
  end

  def verify_folder_ownership
    unless user_signed_in? && current_user == @folder.user
      raise "Trying to access someone else's folder: #{current_user.id} tried to access #{@folder.user_id}'s folder #{@folder.id}"
    end
  end

  def folder_params
    params.require(:folder).permit(:title, :context, :parent_folder_id)
  end

  def set_sidenav_expansion
    @sidenav_expansion = 'writing'
  end
end
