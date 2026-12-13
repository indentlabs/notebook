# Recounts a notebook page's total from its fields' cached counts and, for an edit, records it for
# the day. Usually run straight after CacheAttributeWordCountJob; queued on its own when a field is
# deleted.
class CacheSumAttributeWordCountJob < ApplicationJob
  queue_as :cache

  def perform(entity_type, entity_id)
    entity = entity_type.safe_constantize&.find_by(id: entity_id)
    return if entity.nil?

    save_daily_word_count_changes(entity)
  end

  # edited_at: when the edit was made, which decides the day it counts towards (in the editor's
  #   time zone). Defaults to when this job was queued.
  # editor_id: who made the edit, who gets the words. Defaults to the page's owner.
  # field_count: the edited field's count, as it is in the total now.
  # field_edit: [before, after], the edited field's counts around the edit. Without it (a field
  #   was removed, or a job queued before this change), only the page's total changes: removing
  #   text isn't writing, and the next edit's starting count leaves out whatever changed meanwhile.
  def save_daily_word_count_changes(entity, edited_at: nil, editor_id: nil, field_count: nil, field_edit: nil)
    total = Attribute.where(entity_type: entity.class.name, entity_id: entity.id).sum(:word_count_cache)

    # update_column: validations (a page with no name, say) mustn't stop the count being saved,
    # and the page has already been touched by the edit itself.
    entity.update_column(:cached_word_count, total) unless entity.cached_word_count == total
    return if field_edit.nil?

    editor = (User.find_by(id: editor_id) if editor_id) || entity.user
    return if editor.nil?

    # The page's other fields, plus this field before and after this edit
    others = total - field_count
    before, after = field_edit
    date = WordCountUpdate.date_for(editor, edited_at || enqueued_at || Time.current)
    WordCountUpdate.record_change!(entity, user_id: editor.id, date: date, before: others + before, after: others + after)
  end
end
