class PageCollectionSubmission < ApplicationRecord
  acts_as_paranoid
  
  belongs_to :content, polymorphic: true
  belongs_to :page_collection
  belongs_to :user

  after_create :mark_related_content_public
  after_create :handle_auto_accept
  after_create :create_submission_notification

  after_create :cache_content_name

  scope :accepted, -> { where.not(accepted_at: nil).uniq(&:page_collection_id) }
  scope :editor_picks, -> { where.not(editor_pick_position: nil) }

  validates :editor_pick_position, 
            inclusion: { in: 1..6 }, 
            uniqueness: { scope: :page_collection_id },
            allow_nil: true

  validate :submitter_can_publish_content, on: :create

  def accept!
    update(accepted_at: DateTime.current)

    # Create a stream event for the user that got accepted
    share = ContentPageShare.create(
      user_id:                     self.user_id,
      content_page_type:           PageCollection.name,
      content_page_id:             page_collection_id,
      secondary_content_page_type: content.class.name,
      secondary_content_page_id:   content.id,
      shared_at:                   self.created_at,
      privacy:                     'public',
      message:                     self.explanation
    )

    # Send a notification to all the users following this collection
    page_collection.followers.each do |user|
      user.notifications.create(
        message_html:     "<div><span class='#{content.class.text_color}'>#{ERB::Util.h(content.name)}</span> by <span class='#{User.text_color}'>#{ERB::Util.h(content.user.display_name)}</span> was added to the <span class='#{PageCollection.text_color}'>#{ERB::Util.h(page_collection.title)}</span> Collection.</div>",
        icon:             PageCollection.icon,
        icon_color:       PageCollection.color,
        happened_at:      DateTime.current,
        passthrough_link: Rails.application.routes.url_helpers.page_collection_path(page_collection),
        reference_code:   'collection-submission-accepted'
      )
    end

    # Auto-follow the page collection owner to the share also. There's no share when the submitter
    # can't post to the stream yet (see User#can_publish?).
    page_collection.user.content_page_share_followings.create({content_page_share: share}) if share.persisted?
  end

  # Submitting to a public collection publishes a page, so only its owner can submit one that
  # isn't already public. Documents aren't collectable at all: collections show their full text,
  # and the page types a collection can accept don't include them.
  def submitter_can_publish_content
    return if content.nil?

    if content.is_a?(Document)
      errors.add(:content, "can't be a document")
    elsif content.user_id != user_id && !PermissionService.content_is_publicly_visible?(content: content)
      errors.add(:content, "isn't yours to submit")
    elsif page_collection.try(:privacy) == 'public' && user.present? && !user.can_publish?
      errors.add(:base, User::CONFIRM_EMAIL_TO_PUBLISH_MESSAGE)
    end
  end

  def mark_related_content_public
    if page_collection.try(:privacy) == 'public' && content.user_id == user_id
      content.update(privacy: 'public')
    end
  end

  def handle_auto_accept
    # If the submission was created by the collection owner, we want to automatically approve it.
    # If the collection has opted to automatically accept submissions, we also want to approve it.
    if user == page_collection.user || page_collection.auto_accept?
      update(accepted_at: DateTime.current)

      # Create a "user added a page to their collection" event if the page and the collection are public
      if page_collection.try(:privacy) == 'public'
        share = ContentPageShare.create(
          user_id:                     self.user_id,
          content_page_type:           PageCollection.name,
          content_page_id:             page_collection_id,
          secondary_content_page_type: content.class.name,
          secondary_content_page_id:   content.id,
          shared_at:                   self.created_at,
          privacy:                     'public',
          message:                     self.explanation
        )
      end
    end
  end

  def create_submission_notification
    # If the submission needs reviewed, create a notification for the collection owner
    if user != page_collection.user && !page_collection.auto_accept?
      page_collection.user.notifications.create(
        message_html:     "<div><span class='#{User.text_color}'>#{ERB::Util.h(user.display_name)}</span> submitted the <span class='#{content.class.text_color}'>#{ERB::Util.h(content.name)}</span> #{ERB::Util.h(content_type.downcase)} to your <span class='#{PageCollection.text_color}'>#{ERB::Util.h(page_collection.title)}</span> collection.</div>",
        icon:             PageCollection.icon,
        icon_color:       PageCollection.color,
        happened_at:      DateTime.current,
        passthrough_link: Rails.application.routes.url_helpers.page_collection_pending_submissions_path(page_collection),
        reference_code:   'collection-has-submission'
      )
    end
  end

  def editor_pick?
    editor_pick_position.present?
  end

  private

  def cache_content_name
    update(cached_content_name: content.name)
  end
end
