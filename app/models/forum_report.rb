# Someone reported a forum post (Thredded::Post) or a private message (Thredded::PrivatePost),
# with an optional reason. Reported forum posts also go to the moderation queue (the fork's
# report feature); moderators are pinged on Discord either way. See docs/forum_api.md.
class ForumReport < ApplicationRecord
  REPORTABLE_TYPES = %w[Thredded::Post Thredded::PrivatePost].freeze
  REASON_MAX_LENGTH = 1_000

  belongs_to :user
  belongs_to :reportable, polymorphic: true

  validates :reportable_type, inclusion: { in: REPORTABLE_TYPES }
  validates :reason, length: { maximum: REASON_MAX_LENGTH }

  after_create_commit :notify_moderators

  private

  def notify_moderators
    NotifyDiscordOfForumReportJob.perform_later(id)
  end
end
