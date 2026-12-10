# Turns api_keys into personal access tokens for the API and MCP server.
# Tokens are stored only as a SHA-256 digest; the plaintext is shown to the user once.
# The old plaintext `key` column was never wired to any route and is left alone for now.
class AddPersonalAccessTokenColumnsToApiKeys < ActiveRecord::Migration[6.1]
  def change
    add_column :api_keys, :name,         :string
    add_column :api_keys, :token_digest, :string
    add_column :api_keys, :token_hint,   :string
    add_column :api_keys, :scopes,       :string, null: false, default: 'read'
    add_column :api_keys, :last_used_at, :datetime
    add_column :api_keys, :revoked_at,   :datetime
    add_index  :api_keys, :token_digest, unique: true

    add_column :api_requests, :api_key_id, :integer
    add_index  :api_requests, :api_key_id
  end
end
