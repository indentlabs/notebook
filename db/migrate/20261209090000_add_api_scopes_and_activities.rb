# Which universes a token or connected app may use (see UniverseScope; nil means everything),
# and what each one did, shown under Settings > API tokens.
class AddApiScopesAndActivities < ActiveRecord::Migration[6.1]
  def change
    add_column :api_keys,             :universe_scope, :string
    add_column :oauth_access_grants,  :universe_scope, :string
    add_column :oauth_access_tokens,  :universe_scope, :string

    create_table :api_activities do |t|
      t.references :user,                 null: false, foreign_key: true
      t.references :api_key,              foreign_key: true
      t.references :oauth_application,    foreign_key: true
      t.string     :action,               null: false
      t.string     :subject_type
      t.integer    :subject_id
      t.string     :subject_name
      t.datetime   :created_at,           null: false
    end
    add_index :api_activities, [:user_id, :created_at]
  end
end
