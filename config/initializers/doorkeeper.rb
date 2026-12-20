# frozen_string_literal: true

# Notebook.ai's OAuth 2.1 authorization server, used by MCP clients (Claude, ChatGPT, ...) to
# sign users in to the MCP server at /mcp. See docs/mcp.md.
Doorkeeper.configure do
  orm :active_record

  # Signed-out visitors go through the normal sign-in page (including "Sign in with ...")
  # and come back to the consent screen afterwards.
  resource_owner_authenticator do
    current_user || begin
      store_location_for(:user, request.fullpath)
      redirect_to(new_user_session_path)
      nil
    end
  end

  # Doorkeeper's built-in /oauth/applications admin pages
  admin_authenticator do
    current_user&.site_administrator? || head(:forbidden)
  end

  base_controller 'ApplicationController'

  authorization_code_expires_in 10.minutes
  access_token_expires_in 1.hour
  use_refresh_token

  # Store only digests of tokens and client secrets
  hash_token_secrets
  hash_application_secrets

  # Authorization code with PKCE (S256) only: what MCP's authorization spec requires
  grant_flows %w[authorization_code]

  # The official Notebook.ai mobile app (oauth_applications.first_party) is part of
  # Notebook.ai itself, so signing in to it doesn't ask for consent. See lib/tasks/oauth.rake.
  skip_authorization do |_resource_owner, client|
    client.application.try(:first_party?)
  end
  force_pkce
  pkce_code_challenge_methods %w[S256]

  default_scopes  :read
  optional_scopes :write
  enforce_configured_scopes

  # Which universes the user allowed on the consent screen (see UniverseScope). Copied from the
  # grant to every access token and refreshed token.
  custom_access_token_attributes [:universe_scope]

  # Native clients like Claude Code redirect to http://localhost or 127.0.0.1 on any port (RFC 8252)
  force_ssl_in_redirect_uri { |uri| !OauthClientRegistration::LOOPBACK_HOSTS.include?(uri.host) }
  allow_blank_redirect_uri false

  realm 'Notebook.ai'
end

# Doorkeeper already ignores the port when matching loopback IP redirect URIs (RFC 8252 7.3).
# Claude Code also uses http://localhost:<port>/callback, so treat "localhost" the same way.
module DoorkeeperLocalhostLoopback
  def loopback_uri?(uri)
    uri.host == 'localhost' || super
  end
end
Doorkeeper::OAuth::Helpers::URIChecker.singleton_class.prepend(DoorkeeperLocalhostLoopback)
