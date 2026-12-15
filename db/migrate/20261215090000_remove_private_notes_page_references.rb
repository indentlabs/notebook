# Private notes no longer create page references (see UpdateTextAttributeReferencesJob).
# Remove the ones made before that, so they don't linger on references views.
class RemovePrivateNotesPageReferences < ActiveRecord::Migration[6.1]
  def up
    execute <<~SQL
      DELETE FROM page_references
      WHERE attribute_field_id IN (
        SELECT id FROM attribute_fields WHERE old_column_source = 'private_notes'
      )
    SQL
  end

  def down
    # Nothing to restore: saving a page's private notes no longer recreates these.
  end
end
