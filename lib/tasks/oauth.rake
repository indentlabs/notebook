namespace :oauth do
  # Creates (or updates) the OAuth client for the official Notebook.ai mobile app and prints its
  # client id, which the app is built with. It's a public client (PKCE, no secret), skips the
  # consent screen and may delete pages (see ApiCredential#can_delete?).
  #
  #   rake oauth:mobile_app
  #   MOBILE_APP_REDIRECT_URIS="notebookai://oauth/callback exp://127.0.0.1:8081/--/oauth/callback" rake oauth:mobile_app
  desc 'Create or update the OAuth client for the official mobile app'
  task mobile_app: :environment do
    uid           = ENV.fetch('MOBILE_APP_CLIENT_ID', 'notebook-mobile')
    redirect_uris = ENV.fetch('MOBILE_APP_REDIRECT_URIS', 'notebookai://oauth/callback').split

    application = Doorkeeper::Application.find_or_initialize_by(uid: uid)
    application.assign_attributes(
      name:              'Notebook.ai for iOS and Android',
      redirect_uri:      redirect_uris.join("\n"),
      scopes:            'read write',
      confidential:      false,
      first_party:       true,
      registration_type: 'manual'
    )
    application.save!

    puts "Mobile app OAuth client: #{application.uid}"
    puts "Redirect URIs: #{redirect_uris.join(', ')}"
  end
end
