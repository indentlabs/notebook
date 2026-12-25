# Offline sync for the mobile app (see docs/mobile_sync.md).
#
# `uuid` lets a device create rows offline and refer to them before the server has given them
# an integer id. `sync_version` is a global, ever-increasing change counter (a Postgres
# sequence) bumped on every insert, update and soft delete, so a device can ask for
# "everything that changed since version N".
#
# Both columns start out empty on existing rows. They're filled in lazily the first time a
# user's data is pulled (SyncBackfill), so this migration doesn't rewrite large tables.
class AddSyncColumns < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  PAGE_TABLES = %w[
    universes characters locations items buildings conditions continents countries creatures
    deities floras foods governments groups jobs landmarks languages lores magics planets races
    religions scenes schools sports technologies towns traditions vehicles documents timelines
  ].freeze

  def up
    if postgres?
      execute 'CREATE SEQUENCE IF NOT EXISTS sync_version_seq'
    end

    (PAGE_TABLES + %w[attribute_categories attribute_fields attributes]).each do |table|
      add_column table, :uuid, :string, limit: 36 unless column_exists?(table, :uuid)
      add_column table, :sync_version, :bigint unless column_exists?(table, :sync_version)
      add_index table, :uuid, unique: true, **index_options unless index_exists?(table, :uuid)
    end

    PAGE_TABLES.each do |table|
      add_index table, [:user_id, :sync_version], **index_options unless index_exists?(table, [:user_id, :sync_version])
      next if table == 'universes'

      add_index table, [:universe_id, :sync_version], **index_options unless index_exists?(table, [:universe_id, :sync_version])
    end

    add_index :attribute_categories, [:user_id, :sync_version], **index_options unless index_exists?(:attribute_categories, [:user_id, :sync_version])
    add_index :attribute_fields,     [:user_id, :sync_version], **index_options unless index_exists?(:attribute_fields, [:user_id, :sync_version])
    add_index :attributes, [:attribute_field_id, :sync_version], **index_options unless index_exists?(:attributes, [:attribute_field_id, :sync_version])
    add_index :attributes, [:entity_type, :entity_id, :sync_version], name: 'index_attributes_on_entity_and_sync_version', **index_options unless index_exists?(:attributes, [:entity_type, :entity_id, :sync_version])
  end

  def down
    (PAGE_TABLES + %w[attribute_categories attribute_fields attributes]).each do |table|
      remove_column table, :uuid if column_exists?(table, :uuid)
      remove_column table, :sync_version if column_exists?(table, :sync_version)
    end
    execute 'DROP SEQUENCE IF EXISTS sync_version_seq' if postgres?
  end

  private

  def postgres?
    connection.adapter_name.downcase.include?('postg')
  end

  # Large tables (attributes especially) are indexed without locking writes in production
  def index_options
    postgres? ? { algorithm: :concurrently } : {}
  end
end
