class CreateSyncTombstonesAndMutations < ActiveRecord::Migration[6.1]
  def change
    # Tells one user's devices to drop a row they can no longer see: it was deleted for good,
    # moved out of a universe they contribute to, or they were removed from its universe.
    create_table :sync_tombstones do |t|
      t.references :user, null: false, index: false
      t.string  :collection,   null: false
      t.string  :record_type,  null: false
      t.bigint  :record_id
      t.string  :uuid,         null: false, limit: 36
      t.string  :reason,       null: false
      t.bigint  :sync_version, null: false
      t.datetime :created_at,  null: false
    end
    add_index :sync_tombstones, [:user_id, :sync_version]

    # Pushed changes already applied, so a device that retries a push after a dropped
    # connection gets the same answer instead of applying the change twice.
    create_table :sync_mutations do |t|
      t.references :user, null: false, index: false
      t.string :mutation_id, null: false, limit: 64
      t.text   :result, null: false
      t.datetime :created_at, null: false
    end
    add_index :sync_mutations, [:user_id, :mutation_id], unique: true
    add_index :sync_mutations, :created_at
  end
end
