# A phone running the Notebook.ai app that asked for push notifications. The token is an Expo
# push token ("ExponentPushToken[...]"); ForumPushNotifier sends to it through Expo's push service.
class PushDevice < ApplicationRecord
  TOKEN_FORMAT = /\AExpo(nent)?PushToken\[[\w\-]+\]\z/
  PLATFORMS    = %w[ios android].freeze

  belongs_to :user

  validates :token, presence: true, uniqueness: true, format: { with: TOKEN_FORMAT }
  validates :platform, inclusion: { in: PLATFORMS }, allow_nil: true

  # Registers a phone for this person. A token moves to whoever signed in on that phone last.
  def self.register!(user:, token:, platform: nil)
    device = find_or_initialize_by(token: token)
    device.update!(user: user, platform: platform.presence, last_registered_at: Time.current)
    device
  end
end
