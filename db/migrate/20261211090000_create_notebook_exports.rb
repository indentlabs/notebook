class CreateNotebookExports < ActiveRecord::Migration[6.1]
  def change
    create_table :notebook_exports do |t|
      t.integer  :user_id, null: false
      t.string   :status, null: false, default: 'queued'
      t.boolean  :include_images, null: false, default: true
      t.json     :counts
      t.text     :error_message
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps
    end
    add_index :notebook_exports, [:user_id, :created_at]
  end
end
