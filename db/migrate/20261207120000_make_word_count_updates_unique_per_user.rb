# A collaborator writing on someone else's page gets their own word count row for the day, so the
# unique key gains user_id: one row per entity, per person, per day. Rows that are unique on the old
# key are unique on the new one too, so the build only fails if the old index isn't valid and
# duplicates slipped in; remove those and run it again. Built concurrently on Postgres, so the table
# stays writable; lookups by (entity, day) still use its leading columns.
class MakeWordCountUpdatesUniquePerUser < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  OLD_INDEX = 'index_word_count_updates_unique_entity_date'.freeze
  NEW_INDEX = 'index_word_count_updates_unique_entity_date_user'.freeze

  def up
    if postgres?
      # A failed concurrent build leaves an INVALID index with the new name, which if_not_exists
      # would then skip, dropping the old index and leaving none that works. Drop it to rebuild.
      remove_index :word_count_updates, name: NEW_INDEX, algorithm: :concurrently if invalid_index_exists?(NEW_INDEX)
      execute 'SET statement_timeout = 0'
    end

    add_index :word_count_updates, [:entity_type, :entity_id, :for_date, :user_id],
              unique: true, name: NEW_INDEX, if_not_exists: true, **concurrently
    remove_index :word_count_updates, name: OLD_INDEX, if_exists: true, **concurrently
  ensure
    execute 'RESET statement_timeout' if postgres?
  end

  # Fails if two people have since written on the same entity on the same day
  def down
    if postgres?
      remove_index :word_count_updates, name: OLD_INDEX, algorithm: :concurrently if invalid_index_exists?(OLD_INDEX)
      execute 'SET statement_timeout = 0'
    end

    add_index :word_count_updates, [:entity_type, :entity_id, :for_date],
              unique: true, name: OLD_INDEX, if_not_exists: true, **concurrently
    remove_index :word_count_updates, name: NEW_INDEX, if_exists: true, **concurrently
  ensure
    execute 'RESET statement_timeout' if postgres?
  end

  private

  def postgres?
    connection.adapter_name == 'PostgreSQL'
  end

  def concurrently
    postgres? ? { algorithm: :concurrently } : {}
  end

  def invalid_index_exists?(name)
    select_value(<<~SQL).present?
      SELECT 1 FROM pg_index
      JOIN pg_class ON pg_class.oid = pg_index.indexrelid
      WHERE pg_class.relname = #{connection.quote(name)} AND NOT pg_index.indisvalid
    SQL
  end
end
