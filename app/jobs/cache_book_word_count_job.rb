class CacheBookWordCountJob < ApplicationJob
  queue_as :cache

  # previous_word_count / edited_word_count: the book's counts before and after the edit (see
  # Book#enqueue_word_count_update), which the day's row records.
  # edited_at / count_words: see CacheAttributeWordCountJob#perform.
  # editor_id: who made the edit, who gets the words (the book's owner if unknown).
  def perform(book_id, previous_word_count = nil, edited_word_count = nil, editor_id = nil, edited_at: nil, count_words: true)
    book = Book.find_by(id: book_id)
    return if book.nil?

    total_word_count = Book.word_count_of(book.description, book.blurb)
    cached_before = book.cached_word_count

    # Cache the total word count on the model
    book.update_column(:cached_word_count, total_word_count) unless cached_before == total_word_count

    editor = (User.find_by(id: editor_id) if editor_id) || book.user
    return if editor.nil?

    # The day the edit was made (when this job was queued, not when it runs), in the editor's time zone
    date = WordCountUpdate.date_for(editor, edited_at || enqueued_at || Time.current)
    after = edited_word_count || total_word_count
    WordCountUpdate.record_change!(book, user_id: editor.id, date: date,
                                   before: count_words ? (previous_word_count || cached_before) : after, after: after)
  end
end
