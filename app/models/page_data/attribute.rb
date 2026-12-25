class Attribute < ApplicationRecord
  acts_as_paranoid
  include Syncable

  belongs_to :user
  belongs_to :attribute_field
  belongs_to :entity, polymorphic: true, touch: true

  validates :attribute_field_id, uniqueness: {
    scope: [:entity_type, :entity_id],
    conditions: -> { where(deleted_at: nil) },
    message: "already has a value for this entity"
  }

  include HasChangelog

  include Authority::Abilities
  self.authorizer_name = 'AttributeAuthorizer'

  include HasPrivacy

  after_save do
    if self.attribute_field.field_type == 'universe' && self.value.present?
      entity.update(universe_id: self.value.to_i)
      # todo probably need permissions service here also
    end
  end

  # Wait for multi-field writes to commit so workers read the new value.
  after_commit :enqueue_mentions, on: [:create, :update], if: :saved_change_to_value?
  after_destroy :remove_page_references

  after_commit :enqueue_word_count_jobs, on: [:create, :update]
  after_commit :recount_page_after_removal, on: :destroy

  # How long a page waits to be recounted after a field is deleted, so deleting a whole category
  # (or a template field across every page) recounts each page once rather than once per field.
  REMOVAL_RECOUNT_DELAY = 1.minute

  # Texts longer than this aren't counted in the request; the job falls back to the field's cache.
  MAX_COUNTED_IN_REQUEST = 500_000

  def enqueue_word_count_jobs
    # Recount this field, then the page it belongs to (in that order, in one job), crediting the
    # words to whoever made the edit: on a shared universe, that can be a collaborator rather than
    # the page's owner. The counts from before and after this edit go with it, so the job records
    # exactly this edit even if someone else changes the field before it runs.
    prose = CacheAttributeWordCountJob::NON_PROSE_FIELD_TYPES.exclude?(attribute_field&.field_type)
    WordCountUpdate.count_edit(
      CacheAttributeWordCountJob,
      self.id,
      recount_page:        true,
      previous_word_count: (count_in_request(value_before_last_save) if prose),
      edited_word_count:   (count_in_request(value) if prose),
      editor_id:           Current.user&.id
    )
  rescue RedisClient::Error, Redis::BaseError => e
    # Any Redis trouble, not only a refused connection: the attribute is already saved
    Rails.logger.error "[WordCount] Redis unavailable - word count jobs not enqueued for Attribute##{id}: #{e.message}"
    # No inline fallback - would be DDoS risk with large documents
  end

  # A deleted field's words no longer count towards its page. Without a recount, the page's total
  # stayed too high, and the next day's writing on it was cancelled out by the "missing" words.
  def recount_page_after_removal
    return unless CacheLock.acquire("word_counts/#{entity_type}/#{entity_id}/recount", expires_in: REMOVAL_RECOUNT_DELAY)

    CacheSumAttributeWordCountJob.set(wait: REMOVAL_RECOUNT_DELAY).perform_later(entity_type, entity_id)
  rescue RedisClient::Error, Redis::BaseError => e
    Rails.logger.error "[WordCount] Redis unavailable - page recount not enqueued after deleting Attribute##{id}: #{e.message}"
  end

  after_save do
    entity.touch
  end

  private

  def enqueue_mentions
    return if %w[name universe tags link].include?(attribute_field.field_type)

    UpdateTextAttributeReferencesJob.perform_later(id)
  rescue RedisClient::Error, Redis::BaseError => e
    Rails.logger.error "[Mentions] Could not enqueue Attribute##{id}: #{e.message}"
  end

  def remove_page_references
    PageReference.where(referencing_page_type: entity_type, referencing_page_id: entity_id,
                        attribute_field_id: attribute_field_id).missing_source.delete_all
  end

  def count_in_request(text)
    text = text.to_s
    WordCountService.count(text) if text.bytesize <= MAX_COUNTED_IN_REQUEST
  end
end
