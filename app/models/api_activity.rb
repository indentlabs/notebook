# One thing an API token or connected app did on a user's behalf (see Settings > API tokens).
class ApiActivity < ApplicationRecord
  belongs_to :user
  belongs_to :api_key, optional: true
  belongs_to :oauth_application, class_name: 'Doorkeeper::Application', optional: true

  LABELS = {
    'create_page'     => 'Created',
    'update_page'     => 'Edited',
    'create_document' => 'Created document',
    'update_document' => 'Edited document',
    'delete_page'     => 'Moved to trash',
    'get_page'        => 'Read',
    'get_document'    => 'Read document',
    'get_universe_overview' => 'Read universe'
  }.freeze

  def self.record!(credential, action, subject = nil, name: nil)
    return if credential.nil? || credential.session?

    create!(
      user:              credential.user,
      api_key:           credential.api_key,
      oauth_application: credential.oauth_application,
      action:            action.to_s,
      subject_type:      subject&.class&.name,
      subject_id:        subject&.id,
      subject_name:      (name || subject.try(:name) || subject.try(:title)).to_s.truncate(150).presence
    )
  rescue StandardError => e
    Rails.logger.error "[ApiActivity] couldn't record #{action}: #{e.message}"
  end

  def label
    LABELS.fetch(action) { action.humanize }
  end
end
