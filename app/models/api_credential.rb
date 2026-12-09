# Who an API or MCP request is acting for, whichever way it authenticated: a personal access
# token from Settings > API tokens (ApiKey), or an OAuth access token issued to a connected
# app like Claude or ChatGPT (Doorkeeper::AccessToken).
class ApiCredential
  attr_reader :user, :scopes, :api_key, :oauth_token

  def self.authenticate(raw_token)
    return nil if raw_token.blank?

    if raw_token.start_with?(ApiKey::TOKEN_PREFIX)
      api_key = ApiKey.authenticate(raw_token)
      return api_key && new(user: api_key.user, scopes: api_key.scope_list, api_key: api_key)
    end

    oauth_token = Doorkeeper::AccessToken.by_token(raw_token)
    return nil unless oauth_token&.accessible?

    user = User.find_by(id: oauth_token.resource_owner_id)
    user && new(user: user, scopes: oauth_token.scopes.to_a.map(&:to_s), oauth_token: oauth_token)
  end

  def initialize(user:, scopes:, api_key: nil, oauth_token: nil)
    @user        = user
    @scopes      = scopes
    @api_key     = api_key
    @oauth_token = oauth_token
  end

  def allows?(scope)
    scopes.include?(scope.to_s)
  end

  def oauth_application
    oauth_token&.application
  end
end
