# Devise confirmable columns, used so that a new email address must be confirmed
# before it replaces the old one. Existing accounts are left unconfirmed; that
# doesn't block sign-in (config.allow_unconfirmed_access_for = nil).
class AddConfirmableToUsers < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  def change
    add_column :users, :confirmation_token, :string
    add_column :users, :confirmed_at, :datetime
    add_column :users, :confirmation_sent_at, :datetime
    add_column :users, :unconfirmed_email, :string

    # Build the index without blocking writes to users on Postgres
    index_options = { unique: true }
    index_options[:algorithm] = :concurrently if connection.adapter_name =~ /postg/i
    add_index :users, :confirmation_token, **index_options
  end
end
