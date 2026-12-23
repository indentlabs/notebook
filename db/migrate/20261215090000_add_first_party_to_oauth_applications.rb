# The official Notebook.ai mobile app is a first-party OAuth client: it skips the consent
# screen and may delete pages (to the trash). Connected third-party apps never can.
class AddFirstPartyToOauthApplications < ActiveRecord::Migration[6.1]
  def change
    add_column :oauth_applications, :first_party, :boolean, default: false, null: false
  end
end
