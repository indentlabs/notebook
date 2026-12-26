# frozen_string_literal: true
class ApplicationController < ActionController::Base
  include DocumentUnlocks

  protect_from_forgery

  before_action :set_current_user
  before_action :remember_referral_code
  before_action :set_universe_session
  before_action :set_universe_scope

  before_action :cache_most_used_page_information
  before_action :cache_forums_unread_counts

  before_action :set_metadata

  def content_type_from_controller(content_controller_name)
    content_controller_name.to_s.chomp('Controller').singularize.constantize
  end

  private

  def set_current_user
    Current.user = current_user if user_signed_in?
  end

  # Someone can follow a referral link to any page and sign up a few pages later, so keep the
  # code until they do. Collaboration invites sent before 2027 call it referral_code.
  def remember_referral_code
    return if user_signed_in?

    code = params[:referral].presence || params[:referral_code].presence
    session[:referral] = code if code.is_a?(String) && code.length <= 100
  end

  def require_premium_plan
    unless user_signed_in? && current_user.on_premium_plan?
      return redirect_back(fallback_location: root_path, notice: "Doing that requires Premium access.")
    end
  end

  def require_admin_access
    unless user_signed_in? && current_user.site_administrator
      return redirect_to root_path, notice: "You don't have permission to view that!"
    end
  end

  def set_metadata
    @page_title       ||= ''
    @page_keywords    ||= %w[writing author novel character fiction fantasy universe creative dnd roleplay game design]
    @page_description ||= 'Notebook.ai is a set of tools for writers and roleplayers to create magnificent universes — and everything within them.'
  end

  def set_universe_session
    if params[:universe].present? && user_signed_in?
      if params[:universe] == 'all'
        session.delete(:universe_id)
      elsif params[:universe].is_a?(String) && params[:universe].to_i.to_s == params[:universe]
        found_universe = Universe.find_by(id: params[:universe])
        found_universe = nil unless found_universe.user_id == current_user.id || found_universe.contributors.pluck(:user_id).include?(current_user.id)
        session[:universe_id] = found_universe.id if found_universe
      end

      # Send the user back where they came from, if that's a page on this site
      return_path = local_return_path(params[:return_to])
      redirect_to return_path and return if return_path
    end
  end

  # Returns a path on this site ("/path?query#fragment") for a user-supplied
  # return target, or nil if it isn't one. Absolute URLs are only accepted
  # when they point at the current host, and are reduced to their path.
  def local_return_path(target)
    return nil unless target.is_a?(String)

    target = target.strip
    return nil if target.empty?
    # Browsers treat "\" like "/", and control characters can be stripped
    # before the URL is read, so neither belongs in a return path.
    return nil if target.match?(/[\\[:cntrl:]]/)

    uri = URI.parse(target)
    if uri.scheme || uri.host || uri.userinfo || uri.port
      return nil unless %w[http https].include?(uri.scheme&.downcase)
      return nil unless uri.userinfo.nil? && uri.host.to_s.casecmp?(request.host)
    end

    path = uri.path.to_s
    path = '/' if path.empty? && uri.host
    return nil unless path.start_with?('/') && !path.start_with?('//')

    path += "?#{uri.query}" if uri.query
    path += "##{uri.fragment}" if uri.fragment
    path
  rescue URI::InvalidURIError
    nil
  end

  def set_universe_scope
    if user_signed_in? && session.key?(:universe_id)
      @universe_scope = Universe.find_by(id: session[:universe_id])

      if @universe_scope && @universe_scope.user_id != current_user.try(:id)
        # Verify the current user has access to this universe by looking up their
        # universe contributorship
        contributorship = Contributor.find_by(
          user:     current_user,
          universe: @universe_scope
        )

        if contributorship.nil?
          # If the user doesn't have current contributor access to this universe,
          # then revert back to unscoped universe actions
          @universe_scope = nil
        end
      end

    else
      @universe_scope = nil
    end
  end

  # Cache some super-common stuff we need for every page. For example, content lists for the side nav. This is a catch-all for most pages that render
  # UI, but methods are also free to skip this filter and call the individual cache methods they need instead.
  def cache_most_used_page_information
    return unless user_signed_in?

    # Only what every layout needs. The full page list (current_user_content), the
    # recently/most edited lists and the per-type counts load on first use.
    cache_activated_content_types
    cache_notifications
  end

  helper_method :current_user_content, :current_user_content_loaded?, :current_user_page_count, :recently_edited_pages

  # Every page the user owns (scoped to @universe_scope), grouped by type. Expensive
  # for big notebooks: only call it where a page really lists all of them.
  def current_user_content
    cache_current_user_content
    @current_user_content
  end

  def current_user_content_loaded?
    !@current_user_content.nil?
  end

  def recently_edited_pages
    cache_recently_edited_pages
  end

  # Sidebar/navbar counts without loading any pages.
  def current_user_page_count(type)
    current_user_page_counts.fetch(type, 0)
  end

  def current_user_page_counts
    return @current_user_page_counts if @current_user_page_counts
    return @current_user_page_counts = {} unless user_signed_in?

    # Counts from an already-loaded list would include contributor pages that the
    # linkables cache appends, so always count from the database.
    cache_activated_content_types
    @current_user_page_counts = current_user.content_counts(
      content_types: @activated_content_types + [Universe.name],
      universe_id:   @universe_scope.try(:id)
    )

    scope = ->(relation) { @universe_scope ? relation.where(universe_id: @universe_scope.id) : relation }
    @current_user_page_counts['Timeline'] = scope.call(current_user.timelines).count
    @current_user_page_counts['Document'] = scope.call(current_user.documents.unarchived).count
    @current_user_page_counts['Book']     = scope.call(current_user.books.unarchived).count
    @current_user_page_counts['PageCollection'] = current_user.page_collections.count
    @current_user_page_counts
  end

  def cache_activated_content_types
    @activated_content_types ||= if user_signed_in?
      (
        # Use config to dictate order, but AND to only include what a user has turned on
        Rails.application.config.content_type_names[:all] & current_user.user_content_type_activators.pluck(:content_type)
      )
    else
      []
    end
  end

  def cache_current_user_content
    return if @current_user_content

    @current_user_content = {}
    return unless user_signed_in?

    cache_activated_content_types

    # We always want to cache Universes, even if they aren't explicitly turned on.
    @current_user_content = current_user.content(
      content_types: @activated_content_types + [Universe.name], 
      universe_id:   @universe_scope.try(:id)
    )

    # Due to the way we loop over @current_user_content (page, list) later, we want to make sure that we
    # at least have an empty list for all activated content types -- otherwise we may skip over the contributor
    # content injection for a type that a user doesn't have ANY pages for.
    @activated_content_types.each do |content_type|
      @current_user_content[content_type] ||= []
    end

    # Likewise, we should also always cache Timelines, Documents, & Books
    if @universe_scope
      @current_user_content['Timeline'] = current_user.timelines.where(universe_id: @universe_scope.try(:id)).to_a
      @current_user_content['Document'] = current_user.documents.unarchived.where(universe_id: @universe_scope.try(:id)).order('updated_at DESC').to_a
      @current_user_content['Book'] = current_user.books.unarchived.where(universe_id: @universe_scope.try(:id)).order('updated_at DESC').to_a
    else
      @current_user_content['Timeline'] = current_user.timelines.to_a
      @current_user_content['Document'] = current_user.documents.unarchived.order('updated_at DESC').to_a
      @current_user_content['Book'] = current_user.books.unarchived.order('updated_at DESC').to_a
    end
  end

  def cache_notifications
    @user_notifications ||= if user_signed_in?
      current_user.notifications.order('happened_at DESC').limit(100)
    else
      []
    end
  end

  def cache_recently_created_pages(amount=50)
    cache_current_user_content

    @recently_created_pages = if user_signed_in?
      @current_user_content.values.flatten
        .sort_by(&:created_at)
        .last(amount)
        .reverse
    else
      []
    end
  end

  def cache_recently_edited_pages(amount=50)
    cache_current_user_content

    @recently_edited_pages ||= if user_signed_in?
      @current_user_content.values.flatten
        .sort_by(&:updated_at)
        .last(amount)
        .reverse
    else
      []
    end
  end

  def cache_most_edited_pages(amount=50)
    cache_current_user_content

    @most_edited_pages ||= if user_signed_in?
      # Get all user's content
      all_content = @current_user_content.values.flatten

      # Fetch all edit counts in a single query (fixes N+1)
      edit_counts = ContentChangeEvent.where(user_id: current_user.id)
                                      .group(:content_type, :content_id)
                                      .count

      # Map content to their edit counts using hash lookup
      content_with_edit_counts = all_content.map do |content_page|
        edit_count = edit_counts[[content_page.page_type, content_page.id]] || 0
        [content_page, edit_count]
      end
      
      # Sort by edit count (descending) and take the top pages
      # Keep both content page and edit count for the view
      content_with_edit_counts
        .sort_by { |content_page, edit_count| -edit_count }
        .first(amount)
    else
      []
    end
  end

  def cache_forums_unread_counts
    @unread_threads ||= if user_signed_in?
      Thredded::Topic.unread_followed_by(current_user).count
    else
      0
    end

    @unread_private_messages ||= if user_signed_in?
      Thredded::PrivateTopic
        .for_user(current_user)
        .unread(current_user)
        .count
    else
      0
    end
  end

  def cache_contributable_universe_ids
    cache_current_user_content

    @contributable_universe_ids ||= if user_signed_in?
      current_user.contributable_universe_ids
    else
      []
    end
  end

  def cache_linkable_content_for_each_content_type
    return unless user_signed_in?

    cache_contributable_universe_ids
    cache_current_user_content
    
    linkable_classes = @activated_content_types
    linkable_classes += %w(Document Timeline Book)

    @linkables_cache = {} # Cache is list of [[page_name, page_id], [page_name, page_id], ...]
    @linkables_raw   = {} # Raw is list of objects [#{page}, #{page}, ...]

    @current_user_content.each do |page_type, content_list|
      # We already have our own list of content by the current user in @current_user_content,
      # so all we need to grab is additional pages in contributable universes
      @linkables_raw[page_type] = @current_user_content[page_type]

      # Add contributor content
      if @contributable_universe_ids.any?
        existing_page_ids = @linkables_raw[page_type].map(&:id)

        pages_to_add = if page_type == Universe.name
          page_type.constantize.where(id: @contributable_universe_ids)
                               .where.not(id: existing_page_ids)
                               .where.not(user_id: current_user.id)
        else
          page_type.constantize.where(universe_id: @contributable_universe_ids)
                               .where.not(id: existing_page_ids)
                               .where.not(user_id: current_user.id)
        end

        # If we're scoped to a universe, also scope contributor content pulled to that
        # universe. If we're not, leave it as all contributor content.
        if @universe_scope && pages_to_add.klass.name != 'Universe'
          pages_to_add = pages_to_add.where(universe: @universe_scope)
        end

        filtered_fields = ContentPage.polymorphic_content_fields.map(&:to_s)
        filtered_fields.push 'universe_id' unless page_type == Universe.name
        pages_to_add.each do |page_data|
          filtered_page_data = page_data.attributes.slice(*filtered_fields)
          @linkables_raw[page_type].push ContentPage.new(filtered_page_data)
        end
      end

      # We can't properly display or @-mention content without a name set, so we explicitly
      # reject it here. However, this is a bit of a code-smell: why is there content without
      # a name set?
      @linkables_raw[page_type].reject!  { |page| page.name.nil? }

      # Finally, we want to sort our linkables cache once so we don't have to sort it again
      @linkables_raw[page_type].sort_by! { |page| page.name.downcase }.compact!

      # Lastly, build our name/id cache as well
      @linkables_cache[page_type] = @linkables_raw[page_type].map { |page| [page.name, page.id] }
    end
  end

  # Preloads everything cover_image / content_image_tag need for a list of
  # pages (possibly of mixed types) so rendering a page of cards costs a fixed
  # number of queries instead of two per card.
  def preload_cover_images(records)
    records = Array(records).compact.select { |record| record.class.include?(HasImageUploads) }
    return if records.empty?

    records.group_by(&:class).each_value do |group|
      klass = group.first.class

      # Generic rows from User#content: look the galleries up by page_type + id.
      if klass == ContentPage
        keys = group.map { |page| [page.page_type, page.id] }
        uploads = ImageUpload.where(content_type: keys.map(&:first).uniq, content_id: keys.map(&:last).uniq)
                             .group_by { |upload| [upload.content_type, upload.content_id] }
        commissions = BasilCommission.where(entity_type: keys.map(&:first).uniq, entity_id: keys.map(&:last).uniq)
                                     .where.not(saved_at: nil).includes(image_attachment: :blob)
                                     .group_by { |commission| [commission.entity_type, commission.entity_id] }
        group.each { |page| page.preload_gallery(uploads.fetch([page.page_type, page.id], []), commissions.fetch([page.page_type, page.id], [])) }
        next
      end

      has_uploads = klass.reflect_on_association(:image_uploads).present?
      has_basil   = klass.reflect_on_association(:basil_commissions).present?

      # Records that came out of a cache can carry stale, already-loaded
      # associations, which the preloader would otherwise leave alone.
      group.each do |record|
        record.association(:image_uploads).reset if has_uploads
        record.association(:basil_commissions).reset if has_basil
      end

      ActiveRecord::Associations::Preloader.new.preload(group, :image_uploads) if has_uploads
      ActiveRecord::Associations::Preloader.new.preload(group, { basil_commissions: { image_attachment: :blob } }) if has_basil
    end
  end
  helper_method :preload_cover_images

end
