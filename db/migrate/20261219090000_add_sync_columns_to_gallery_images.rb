# Gallery images sync to the mobile app (the `images` collection, see docs/mobile_sync.md).
# Uploads and saved Basil images both get a uuid and a sync version, filled in the first time
# they're pulled (SyncBackfill), so existing rows aren't rewritten here.
class AddSyncColumnsToGalleryImages < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  TABLES = %w[image_uploads basil_commissions].freeze

  def up
    TABLES.each do |table|
      add_column table, :uuid, :string, limit: 36 unless column_exists?(table, :uuid)
      add_column table, :sync_version, :bigint unless column_exists?(table, :sync_version)
      add_index table, :uuid, unique: true, **index_options unless index_exists?(table, :uuid)
    end

    add_index :image_uploads, [:content_type, :content_id, :sync_version], name: 'index_image_uploads_on_content_and_sync_version', **index_options unless index_exists?(:image_uploads, [:content_type, :content_id, :sync_version])
    add_index :basil_commissions, [:entity_type, :entity_id, :sync_version], name: 'index_basil_commissions_on_entity_and_sync_version', **index_options unless index_exists?(:basil_commissions, [:entity_type, :entity_id, :sync_version])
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
