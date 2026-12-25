# Forums in the mobile app (see docs/forum_api.md):
# - users.forum_guidelines_accepted_at: when someone agreed to the community guidelines, which the
#   app asks for once before a first post (app store rules for user-generated content)
# - forum_reports: who reported a forum post or private message, and why
# - push_devices: phones that get push notifications for replies, mentions and messages
class AddForumApiTables < ActiveRecord::Migration[6.1]
  def change
    add_column :users, :forum_guidelines_accepted_at, :datetime

    create_table :forum_reports do |t|
      t.references :user, null: false
      t.string     :reportable_type, null: false
      t.bigint     :reportable_id, null: false
      t.text       :reason
      t.timestamps
    end
    add_index :forum_reports, [:reportable_type, :reportable_id]

    create_table :push_devices do |t|
      t.references :user, null: false
      t.string     :token, null: false
      t.string     :platform
      t.datetime   :last_registered_at
      t.timestamps
    end
    add_index :push_devices, :token, unique: true
  end
end
