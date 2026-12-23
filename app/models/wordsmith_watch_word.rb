# A word or phrase a writer has added to Wordsmith's "Words to watch" check, so
# the document editor points it out in their writing on any device.
class WordsmithWatchWord < ApplicationRecord
  MAX_LENGTH   = 60
  MAX_PER_USER = 200

  belongs_to :user

  before_validation { self.word = self.class.normalize(word) }

  validates :word, presence: true, length: { maximum: MAX_LENGTH }, uniqueness: { scope: :user_id }
  validate  :user_has_room, on: :create

  # Stored the way the editor matches them: lowercase, single spaces, straight apostrophes.
  def self.normalize(word)
    word.to_s.tr("‘’", "''").squish.downcase
  end

  private

  def user_has_room
    return unless user && user.wordsmith_watch_words.count >= MAX_PER_USER

    errors.add(:base, "You can watch up to #{MAX_PER_USER} words.")
  end
end
