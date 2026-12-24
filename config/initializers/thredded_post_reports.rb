# Changes we make to Thredded. These used to live in a fork of the gem
# (indentlabs/thredded, branch feature/report-posts); keeping them here lets
# us run released Thredded versions.
#
# - Signed-in members can report a forum post, which puts it back in the
#   moderation queue (POST /forum/action/posts/:id/report). The button is
#   app/views/thredded/posts_common/actions/_report.html.erb.
# - Moderation pages cope with posts whose topic has been deleted (see also
#   app/views/thredded/moderation/_post_moderation_record.html.erb).
# - A member's first forum post links to the user detail their new topic just
#   created (Thredded 2.1's fix, plus a second look just before the insert).
#   Before, the post built a second, unsaved one, whose counter cache Rails
#   8.1 refuses to update.
module ThreddedPostReports
  module PostsController
    def self.prepended(base)
      # Re-declaring the callback replaces Thredded's, adding :report
      base.before_action :assign_messageboard_for_actions, only: %i[mark_as_read mark_as_unread report]
    end

    def report
      authorize_reading post
      # The fork only hid the button from signed-out visitors; check here too
      authorize post, :report?
      post.update(moderation_state: 'pending_moderation')
      respond_to do |format|
        format.html do
          redirect_back fallback_location: post_path(post, user: thredded_current_user),
                        notice: I18n.t('thredded.posts.reported_post')
        end
        format.json { render(json: { reported: true }) }
      end
    end
  end

  module PostPolicy
    def report?
      !@user.is_a?(Thredded::NullUser)
    end
  end

  module PostView
    def can_report?
      @can_report ||= !!@policy.try(:report?)
    end

    def report_path
      Thredded::UrlsHelper.report_post_path(@post)
    end
  end

  module EnsureUserDetail
    private

    def ensure_user_detail
      return unless user
      return if user_detail&.persisted?

      self.user_detail = Thredded::UserDetail.find_by(user_id: user_id) || user_detail || build_user_detail
    end
  end

  # Thredded's preload_first_topic_post assumes every post still has its
  # topic. On the moderation pages a post can outlive its topic, so the
  # preloader comes back empty and Thredded raised NoMethodError.
  module PreloadFirstTopicPost
    def preload_first_topic_post
      posts_table_name = quoted_table_name
      result = all
      owners_by_id = result.each_with_object({}) { |r, h| h[r.postable_id] = r.postable }
      return result if owners_by_id.empty?

      preloader = Thredded::Compat.association_preloader(
        records: owners_by_id.values, associations: [:first_post],
        scope: unscoped.where(<<~SQL.delete("\n"))
          #{posts_table_name}.created_at = (
          SELECT MAX(p2.created_at) from #{posts_table_name} p2 WHERE p2.postable_id = #{posts_table_name}.postable_id)
        SQL
      )
      return result if preloader.empty?

      preloader[0].preloaded_records.each do |post|
        topic = owners_by_id.delete(post.postable_id)
        next unless topic

        topic.association(:first_post).target = post
      end
      result
    end
  end
end

Thredded::Engine.routes.append do
  scope path: 'action' do
    resources :posts, only: [] do
      member do
        post 'report'
      end
    end
  end
end

Rails.application.config.to_prepare do
  Thredded::PostsController.prepend(ThreddedPostReports::PostsController)
  Thredded::PostPolicy.prepend(ThreddedPostReports::PostPolicy)
  Thredded::PostView.prepend(ThreddedPostReports::PostView)
  [Thredded::Post, Thredded::PrivatePost].each do |post_class|
    post_class.prepend(ThreddedPostReports::EnsureUserDetail)
    # A topic's first post is saved through the topic without being validated
    # again, so the before_validation hook alone runs too early: look again
    # just before the insert, once the topic has saved the user detail.
    post_class.before_create :ensure_user_detail
  end
  Thredded::Post.singleton_class.prepend(ThreddedPostReports::PreloadFirstTopicPost)
  Thredded::PrivatePost.singleton_class.prepend(ThreddedPostReports::PreloadFirstTopicPost)
end
