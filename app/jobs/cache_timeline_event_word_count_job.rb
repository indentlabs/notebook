class CacheTimelineEventWordCountJob < ApplicationJob
  queue_as :cache

  # previous_word_count / edited_word_count: the event's counts before and after the edit (see
  # TimelineEvent#enqueue_word_count_update), which the day's row records.
  # edited_at / count_words: see CacheAttributeWordCountJob#perform.
  # editor_id: who made the edit, who gets the words (the timeline's owner if unknown).
  def perform(timeline_event_id, previous_word_count = nil, edited_word_count = nil, editor_id = nil, edited_at: nil, count_words: true)
    timeline_event = TimelineEvent.find_by(id: timeline_event_id)
    return if timeline_event.nil?

    total_word_count = TimelineEvent.word_count_of(timeline_event.title, timeline_event.description)
    cached_before = timeline_event.cached_word_count

    # Cache the total word count on the model
    timeline_event.update_column(:cached_word_count, total_word_count) unless cached_before == total_word_count

    editor = (User.find_by(id: editor_id) if editor_id) || timeline_event.timeline&.user
    return if editor.nil?

    # The day the edit was made (when this job was queued, not when it runs), in the editor's time zone
    date = WordCountUpdate.date_for(editor, edited_at || enqueued_at || Time.current)
    after = edited_word_count || total_word_count
    WordCountUpdate.record_change!(timeline_event, user_id: editor.id, date: date,
                                   before: count_words ? (previous_word_count || cached_before) : after, after: after)
  end
end
