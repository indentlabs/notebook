# Document revisions get a uuid so the mobile app can keep revisions offline and send them up
# later, and refer to a revision before the server has seen it (see docs/mobile_sync.md,
# "Document revisions"). Revisions aren't pulled (a document can have thousands), so they
# need no sync_version. Older rows get a uuid the first time they're listed.
class AddUuidToDocumentRevisions < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  def up
    add_column :document_revisions, :uuid, :string, limit: 36 unless column_exists?(:document_revisions, :uuid)
    add_index :document_revisions, :uuid, unique: true, **index_options unless index_exists?(:document_revisions, :uuid)
  end

  def down
    remove_column :document_revisions, :uuid if column_exists?(:document_revisions, :uuid)
  end

  private

  def index_options
    connection.adapter_name.downcase.include?('postg') ? { algorithm: :concurrently } : {}
  end
end
