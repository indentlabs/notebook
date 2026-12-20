# Builds the JSON the forum API returns (see docs/forum_api.md). The shapes use Notebook's own
# names (board, topic, post, conversation) and never expose Thredded's tables, so the engine behind
# the forums can change without changing the app.
#
# `viewer` is the signed-in user, or a Thredded::NullUser for someone reading signed out.
# `view_context` renders post bodies with the website's Markdown filters, and `base_url` makes
# links in them absolute.
class ForumApiPresenter
  TOPICS_PER_PAGE = Thredded.topics_per_page
  POSTS_PER_PAGE  = Thredded.posts_per_page

  attr_reader :viewer

  def initialize(viewer:, view_context:, base_url:)
    @viewer       = viewer
    @view_context = view_context
    @base_url     = base_url.to_s.chomp('/')
  end

  def signed_in?
    !viewer.thredded_anonymous?
  end

  # A forum author as the app shows them: name, avatar, badges and favorite page type
  def author(user)
    return nil if user.nil?

    @authors ||= {}
    @authors[user.id] ||= {
      id:                 user.id,
      name:               user.display_name,
      username:           user.username.presence,
      avatar_url:         absolute(user.image_url(size: 80)),
      favorite_page_type: valid_page_type(user.favorite_page_type),
      moderator:          !!user.forum_moderator?,
      badge:              (user.forums_badge_text.presence if user.on_premium_plan?),
      profile_url:        (user.private_profile? ? nil : absolute("/users/#{user.to_param}")),
      blocked:            signed_in? && user.blocked_by?(viewer)
    }
  rescue StandardError
    { id: user.id, name: user.display_name, username: user.username.presence, avatar_url: nil,
      favorite_page_type: nil, moderator: false, badge: nil, profile_url: nil, blocked: false }
  end

  def groups(group_views)
    page_types = ForumsLinkbuilderService.content_to_url_map.each_with_object({}) do |(type, url), map|
      map[url.delete_prefix('/forum/')] ||= type.to_s
    end

    group_views.map do |group_view|
      {
        id:     group_view.group&.id,
        name:   group_view.group&.name,
        boards: group_view.messageboards.map { |view| board(view, page_types) }
      }
    end
  end

  def board(view_or_board, page_types = nil)
    messageboard = view_or_board.is_a?(Thredded::Messageboard) ? view_or_board : view_or_board.instance_variable_get(:@messageboard)
    json = {
      id:          messageboard.id,
      slug:        messageboard.slug,
      name:        messageboard.name,
      description: messageboard.description.presence,
      locked:      !!messageboard.locked?,
      url:         absolute("/forum/#{messageboard.slug}")
    }
    if page_types
      json[:page_type] = page_types[messageboard.slug]
    end
    unless view_or_board.is_a?(Thredded::Messageboard)
      last_topic = messageboard.last_topic
      json.merge!(
        topics_count:                 view_or_board.topics_count,
        posts_count:                  view_or_board.posts_count,
        unread_topics_count:          view_or_board.unread_topics_count,
        unread_followed_topics_count: view_or_board.unread_followed_topics_count,
        last_topic:                   last_topic && {
          id:           last_topic.id,
          slug:         last_topic.slug,
          title:        last_topic.title,
          last_post_at: last_topic.last_post_at,
          last_user:    author(last_topic.last_user)
        }
      )
    end
    json
  end

  def category(category)
    { id: category.id, name: category.name }
  end

  # topic_view: a Thredded::TopicView (topic, read state, follow, policy)
  def topic(topic_view)
    topic      = topic_view.to_model
    read_state = topic_view.instance_variable_get(:@read_state)
    policy     = Thredded::TopicPolicy.new(viewer, topic)
    {
      id:                 topic.id,
      slug:               topic.slug,
      title:              topic.title,
      board:              { id: topic.messageboard_id, slug: topic.messageboard.slug, name: topic.messageboard.name },
      author:             author(topic.user),
      last_user:          author(topic.last_user),
      posts_count:        topic.posts_count,
      sticky:             !!topic.sticky?,
      locked:             !!topic.locked?,
      categories:         topic.categories.map { |c| category(c) },
      created_at:         topic.created_at,
      last_post_at:       topic.last_post_at,
      unread:             signed_in? && !topic_view.read?,
      unread_posts_count: signed_in? ? unread_posts_count(read_state, topic) : 0,
      first_unread_page:  read_state.respond_to?(:first_unread_post_page) ? read_state.first_unread_post_page : nil,
      followed:           topic_view.followed?,
      pending:            topic.pending_moderation?,
      url:                absolute("/forum/#{topic.messageboard.slug}/#{topic.slug}"),
      can: {
        reply:  signed_in? && Thredded::PostPolicy.new(viewer, new_post_in(topic)).create?,
        edit:   signed_in? && policy.update?,
        delete: signed_in? && policy.destroy?,
        moderate: signed_in? && policy.moderate?
      }
    }
  end

  def post(post, first_post_id: nil)
    policy = Thredded::PostPolicy.new(viewer, post)
    first  = first_post_id ? post.id == first_post_id : post.first_post_in_topic?
    {
      id:         post.id,
      topic_id:   post.postable_id,
      author:     author(post.user),
      content:    post.content,
      body_html:  body_html(post),
      created_at: post.created_at,
      updated_at: post.updated_at,
      edited:     post.updated_at.present? && post.created_at.present? && post.updated_at > post.created_at + 1.minute,
      first_post: first,
      pending:    post.pending_moderation?,
      url:        absolute("/forum/posts/#{post.id}"),
      can: {
        edit:   signed_in? && policy.update?,
        delete: signed_in? && !first && policy.update?,
        report: signed_in? && policy.report? && post.user_id != viewer.id
      }
    }
  end

  def conversation(private_topic, read_state = nil)
    {
      id:           private_topic.id,
      slug:         private_topic.slug,
      title:        private_topic.title,
      people:       private_topic.users.map { |u| author(u) },
      started_by:   author(private_topic.user),
      last_user:    author(private_topic.last_user),
      posts_count:  private_topic.posts_count,
      last_post_at: private_topic.last_post_at,
      created_at:   private_topic.created_at,
      unread:       read_state ? !read_state.read? : false,
      url:          absolute("/forum/private-topics/#{private_topic.slug}"),
      can: {
        reply: Thredded::PrivatePostPolicy.new(viewer, new_private_post_in(private_topic)).create?
      }
    }
  end

  def private_post(post, first_post_id: nil)
    policy = Thredded::PrivatePostPolicy.new(viewer, post)
    first  = first_post_id ? post.id == first_post_id : post.first_post_in_topic?
    {
      id:              post.id,
      conversation_id: post.postable_id,
      author:          author(post.user),
      content:         post.content,
      body_html:       body_html(post),
      created_at:      post.created_at,
      updated_at:      post.updated_at,
      edited:          post.updated_at.present? && post.created_at.present? && post.updated_at > post.created_at + 1.minute,
      first_post:      first,
      mine:            post.user_id == viewer.id,
      can: {
        edit:   policy.update?,
        delete: !first && policy.update?,
        report: post.user_id != viewer.id
      }
    }
  end

  def pagination(paginated)
    { page: paginated.current_page, total_pages: [paginated.total_pages, 1].max, per_page: paginated.limit_value }
  end

  # The post rendered as on the website: Thredded's Markdown filters, then Notebook's replacements
  # (page links, {@reader}, spam phrases). Links are made absolute so they work in the app.
  def body_html(post)
    html = post.filtered_content(@view_context).to_str
    html = ForumReplacementService.replace_for(html, signed_in? ? viewer : nil) || html
    absolutize_links(html.to_s)
  rescue StandardError => e
    Rails.logger.warn("[ForumApiPresenter] couldn't render post #{post.id}: #{e.class}: #{e.message}")
    ERB::Util.html_escape(post.content.to_s).gsub("\n", '<br>')
  end

  # Markdown text rendered the same way, for the composer's preview
  def preview_html(content)
    html = Thredded::ContentFormatter.new(@view_context).format_content(content.to_s).to_str
    html = ForumReplacementService.replace_for(html, signed_in? ? viewer : nil) || html
    absolutize_links(html.to_s)
  end

  def absolute(path)
    return nil if path.blank?
    return path if path.start_with?('http://', 'https://')
    return "https:#{path}" if path.start_with?('//')

    "#{@base_url}#{path.start_with?('/') ? '' : '/'}#{path}"
  end

  private

  def new_post_in(topic)
    Thredded::Post.new(messageboard: topic.messageboard).tap { |post| post.postable = topic }
  end

  def new_private_post_in(private_topic)
    Thredded::PrivatePost.new.tap { |post| post.postable = private_topic }
  end

  def absolutize_links(html)
    html.gsub(/(\s(?:href|src))=(["'])\/(?!\/)/) { "#{Regexp.last_match(1)}=#{Regexp.last_match(2)}#{@base_url}/" }
  end

  def unread_posts_count(read_state, topic)
    return 0 if read_state.nil?
    return read_state.unread_posts_count if read_state.respond_to?(:unread_posts_count) && read_state.persisted?

    topic.posts_count
  rescue StandardError
    0
  end

  def valid_page_type(name)
    return nil if name.blank?

    Rails.application.config.content_types[:all].map(&:name).include?(name) ? name : nil
  end
end
