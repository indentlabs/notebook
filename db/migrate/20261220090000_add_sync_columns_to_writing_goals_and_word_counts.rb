# Writing goals and the words-written ledger sync to the mobile app too (see docs/mobile_sync.md,
# "Writing goals and words written"). Existing rows get their uuid and first version the first
# time they're pulled (SyncBackfill).
class AddSyncColumnsToWritingGoalsAndWordCounts < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  TABLES = %w[writing_goals word_count_updates].freeze

  def up
    TABLES.each do |table|
      add_column table, :uuid, :string, limit: 36 unless column_exists?(table, :uuid)
      add_column table, :sync_version, :bigint unless column_exists?(table, :sync_version)
      add_index table, :uuid, unique: true, **index_options unless index_exists?(table, :uuid)
      add_index table, [:user_id, :sync_version], **index_options unless index_exists?(table, [:user_id, :sync_version])
    end
  end

  def down
    TABLES.each do |table|
      remove_column table, :uuid if column_exists?(table, :uuid)
      remove_column table, :sync_version if column_exists?(table, :sync_version)
    end
  end

  private

  def index_options
    connection.adapter_name.downcase.include?('postg') ? { algorithm: :concurrently } : {}
  end
end
