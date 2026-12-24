# Builds the JSON the community API returns (see docs/community_api.md): public profiles, the
# Stream (shares and their comments) and page collections.
#
# `viewer` is the signed-in user, or nil for someone reading signed out. `base_url` makes image
# and website links absolute.
class CommunityApiPresenter
  PROFILE_FIELDS = %i[
    bio favorite_author favorite_genre favorite_book favorite_quote location age gender interests
    inspirations occupation other_names website
  ].freeze

  attr_reader :viewer

  def initialize(viewer:, base_url:)
    @viewer   = viewer
    @base_url = base_url.to_s.chomp('/')
  end

  def signed_in?
    viewer.present?
  end

  # --- people ---

  def user(user)
    return nil if user.nil?

    @users ||= {}
    @users[user.id] ||= begin
      {
        id:                 user.id,
        name:               user.display_name,
        username:           user.username.presence,
        avatar_url:         safely { absolute(user.image_url(size: 120)) },
        favorite_page_type: valid_page_type(user.favorite_page_type),
        premium:            safely { user.on_premium_plan? } || false,
        profile_hidden:     !!user.private_profile?,
        profile_url:        (user.private_profile? ? nil : absolute(user.username.present? ? "/@#{user.username}" : "/users/#{user.id}"))
      }
    end
  end

  def profile(user)
    data = user(user).merge(PROFILE_FIELDS.index_with { |field| user.public_send(field).presence })
    data.merge(
      member_since:    user.created_at&.iso8601(3),
      followers_count: user.followers_count.to_i,
      following_count: user.following_count.to_i,
      viewer:          relationship(user)
    )
  end

  # How the signed-in viewer relates to `user`
  def relationship(user)
    return { self: false, following: false, followed_by: false, blocked: false, blocked_by: false } unless signed_in?

    {
      self:        user.id == viewer.id,
      following:   UserFollowing.exists?(user_id: viewer.id, followed_user_id: user.id),
      followed_by: UserFollowing.exists?(user_id: user.id, followed_user_id: viewer.id),
      blocked:     UserBlocking.exists?(user_id: viewer.id, blocked_user_id: user.id),
      blocked_by:  UserBlocking.exists?(user_id: user.id, blocked_user_id: viewer.id)
    }
  end

  # --- pages ---

  # A page as the community shows it: enough for a card. Pages the viewer can't read (they went
  # private after being shared or collected) only say what type they are.
  def page(page)
    return nil if page.nil?
    return { type: page_type_name(page), id: page.id, readable: false } unless readable?(page)

    universe = page.is_a?(Universe) ? nil : page.try(:universe)
    {
      type:        page_type_name(page),
      id:          page.id,
      uuid:        page.try(:uuid),
      readable:    true,
      name:        page_name(page),
      description: excerpt(page_description(page)),
      image_url:   image_url(page),
      universe:    (universe && readable?(universe) ? { id: universe.id, name: universe.name } : nil),
      user:        user(page.try(:user)),
      url:         page_url(page)
    }
  end

  # --- the Stream ---

  def share(share, comments: true)
    data = {
      id:             share.id,
      message:        share.message.presence,
      created_at:     (share.shared_at || share.created_at)&.iso8601(3),
      user:           user(share.user),
      page:           page(share.content_page),
      secondary_page: page(share.secondary_content_page),
      comments_count: visible_comments(share).size,
      following:      signed_in? && share.followed_by?(viewer),
      can_edit:       signed_in? && (share.user_id == viewer.id || viewer.site_administrator?),
      can_delete:     signed_in? && (share.user_id == viewer.id || viewer.site_administrator?),
      url:            absolute("/users/#{share.user_id}/shares/#{share.id}")
    }
    data[:comments] = visible_comments(share).map { |comment| comment(comment, share) } if comments
    data
  end

  def comment(comment, share = comment.content_page_share)
    {
      id:         comment.id,
      message:    comment.message,
      created_at: comment.created_at&.iso8601(3),
      user:       user(comment.user),
      from_op:    comment.user_id == share.user_id,
      can_edit:   signed_in? && comment.user_id == viewer.id,
      can_delete: signed_in? && (comment.user_id == viewer.id || share.user_id == viewer.id || viewer.site_administrator?)
    }
  end

  # --- collections ---

  def collection(collection, details: false)
    data = {
      id:                collection.id,
      title:             collection.title,
      subtitle:          collection.subtitle.presence,
      description:       collection.description.presence,
      color:             collection.color.presence,
      privacy:           collection.privacy,
      page_types:        Array(collection.page_types),
      allow_submissions: !!collection.allow_submissions,
      auto_accept:       !!collection.auto_accept,
      header_image_url:  (collection.custom_header_image? ? safely { absolute(header_url(collection)) } : nil),
      user:              user(collection.user),
      created_at:        collection.created_at&.iso8601(3),
      updated_at:        collection.updated_at&.iso8601(3),
      url:               absolute("/collections/#{collection.id}")
    }
    return data unless details

    owner = signed_in? && collection.user_id == viewer.id
    data.merge(
      followers_count: collection.page_collection_followings.count,
      pages_count:     collection.accepted_submissions.count,
      viewer: {
        owner:       owner,
        following:   signed_in? && collection.followed_by?(viewer),
        can_submit:  signed_in? && (owner || (collection.allow_submissions? && collection.privacy == 'public')),
        pending_submissions: owner ? collection.pending_submissions.count : nil
      }
    )
  end

  def submission(submission)
    {
      id:                   submission.id,
      page:                 page(submission.content),
      explanation:          submission.explanation.presence,
      user:                 user(submission.user),
      submitted_at:         (submission.submitted_at || submission.created_at)&.iso8601(3),
      accepted_at:          submission.accepted_at&.iso8601(3),
      editor_pick_position: submission.editor_pick_position
    }
  end

  # --- helpers ---

  def readable?(page)
    page.respond_to?(:readable_by?) ? page.readable_by?(viewer) : true
  rescue StandardError
    false
  end

  def absolute(path)
    return nil if path.blank?

    path = path.to_s
    return path if path.start_with?('http://', 'https://')
    return "https:#{path}" if path.start_with?('//')

    "#{@base_url}#{path.start_with?('/') ? '' : '/'}#{path}"
  end

  def excerpt(text, length: 300)
    plain = ActionView::Base.full_sanitizer.sanitize(text.to_s).to_s.gsub(/\[\[[^\]]+\]\]/, '').squish
    plain.presence&.truncate(length)
  end

  private

  def visible_comments(share)
    @visible_comments ||= {}
    @visible_comments[share.id] ||= begin
      hidden = hidden_user_ids
      share.share_comments.sort_by(&:created_at).reject { |comment| hidden.include?(comment.user_id) }
    end
  end

  def hidden_user_ids
    return Set.new unless signed_in?

    @hidden_user_ids ||= Set.new(viewer.blocked_users.pluck(:id) + viewer.blocked_by_users.pluck(:id))
  end

  def page_type_name(page)
    case page
    when PageCollection then 'Collection'
    else page.class.name.demodulize
    end
  end

  def page_name(page)
    page.try(:name).presence || page.try(:title).presence
  end

  def page_description(page)
    case page
    when Document       then page.synopsis.presence || page.body
    when PageCollection then page.subtitle.presence || page.description
    else page.try(:description) || page.try(:subtitle)
    end
  rescue StandardError
    nil
  end

  def image_url(page)
    if page.is_a?(PageCollection)
      return page.custom_header_image? ? safely { absolute(header_url(page)) } : nil
    end
    return nil unless page.respond_to?(:cover_image_url)

    safely { absolute(page.cover_image_url(:card, fallback: false)) }
  end

  def header_url(collection)
    image = collection.header_image_url
    image.is_a?(String) ? image : Rails.application.routes.url_helpers.rails_blob_path(image, only_path: true)
  end

  def page_url(page)
    case page
    when PageCollection then absolute("/collections/#{page.id}")
    when Document       then absolute("/documents/#{page.id}")
    when Timeline       then absolute("/plan/timelines/#{page.id}")
    else
      return absolute("/plan/#{page.class.name.downcase.pluralize}/#{page.id}") if Rails.application.config.content_types[:all].include?(page.class)

      nil
    end
  end

  def valid_page_type(name)
    return nil if name.blank?

    Rails.application.config.content_types[:all].map(&:name).include?(name) ? name : nil
  end

  def safely
    yield
  rescue StandardError
    nil
  end
end
