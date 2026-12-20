class CacheAttributeWordCountJob < ApplicationJob
  queue_as :cache

  # These fields store ids, JSON or tag lists rather than prose
  NON_PROSE_FIELD_TYPES = %w[link universe tags].freeze

  # recount_page: also recount the page this field belongs to and record the edit for the day it
  #   was made. Edits pass it; bulk recounts of the caches (rake tasks) don't, so they don't write a
  #   word count row for every page.
  # previous_word_count / edited_word_count: the field's counts from just before and just after the
  #   edit (see Attribute#enqueue_word_count_jobs). Missing for very long texts, and for jobs queued
  #   before they were sent, in which case the field's cache and current text stand in.
  # editor_id: who made the edit, who gets the words (the page's owner if unknown)
  # edited_at: when the edit was made, if not when this job was queued (a change the mobile app
  #   made offline; see WordCountUpdate.count_edit)
  # count_words: false records the edit without crediting its words (the app already counted them)
  def perform(attribute_id, recount_page: false, previous_word_count: nil, edited_word_count: nil, editor_id: nil, edited_at: nil, count_words: true)
    attribute = Attribute.includes(:attribute_field).find_by(id: attribute_id)

    # If the attribute has been deleted since this job was enqueued, just bail.
    # (Deleting it queues a recount of its page; see Attribute#recount_page_after_removal.)
    return if attribute.nil?

    word_count = word_count_for(attribute)
    cached_before = attribute.word_count_cache
    attribute.update_column(:word_count_cache, word_count) unless cached_before == word_count
    return unless recount_page && (entity = attribute.entity)

    # The page total is only recounted after this field's own count is up to date. When the two
    # jobs were queued side by side, a page total summed before the field was recounted missed the
    # words just written, and they were credited to whichever day the page was saved next.
    after  = edited_word_count || word_count
    before = count_words ? (previous_word_count || cached_before || word_count) : after
    CacheSumAttributeWordCountJob.new.save_daily_word_count_changes(
      entity,
      edited_at:   edited_at || enqueued_at || Time.current,
      editor_id:   editor_id,
      field_count: word_count,
      field_edit:  [before, after]
    )
  end

  private

  def word_count_for(attribute)
    return 0 if attribute.value.blank?
    return 0 if NON_PROSE_FIELD_TYPES.include?(attribute.attribute_field&.field_type)

    WordCountService.count(attribute.value)
  end
end
