# A collaborator writing on someone else's page gets their own word count row for the day, so the
# unique key gains user_id: one row per entity, per person, per day. Every existing row is already
# unique on the old key, so the new index can't fail on existing data. Built concurrently on
# Postgres, so the table stays writable; lookups by (entity, day) still use its leading columns.
class MakeWordCountUpdatesUniquePerUser < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  OLD_INDEX = 'index_word_count_updates_unique_entity_date'.freeze
  NEW_INDEX = 'index_word_count_updates_unique_entity_date_user'.freeze

  def up
    add_index :word_count_updates, [:entity_type, :entity_id, :for_date, :user_id],
              unique: true, name: NEW_INDEX, if_not_exists: true, **concurrently
    remove_index :word_count_updates, name: OLD_INDEX, if_exists: true, **concurrently
  end

  # Fails if two people have since written on the same entity on the same day
  def down
    add_index :word_count_updates, [:entity_type, :entity_id, :for_date],
              unique: true, name: OLD_INDEX, if_not_exists: true, **concurrently
    remove_index :word_count_updates, name: NEW_INDEX, if_exists: true, **concurrently
  end

  private

  def concurrently
    connection.index_algorithms.key?(:concurrently) ? { algorithm: :concurrently } : {}
  end
end
