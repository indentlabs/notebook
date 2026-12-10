# Daily request and change counts per token or connected app, for the usage shown under
# Settings > API tokens and the daily limits in ApiUsageDay::LIMITS.
class CreateApiUsageDays < ActiveRecord::Migration[6.1]
  def change
    create_table :api_usage_days do |t|
      t.references :user,              null: false, foreign_key: true
      t.references :api_key,           foreign_key: true
      t.references :oauth_application, foreign_key: true
      t.string     :connection_key,    null: false # "key:<id>" or "app:<id>" (with the user), see ApiCredential#connection_key
      t.date       :day,               null: false
      t.integer    :requests,          null: false, default: 0
      t.integer    :writes,            null: false, default: 0
    end
    add_index :api_usage_days, [:connection_key, :user_id, :day], unique: true
  end
end
