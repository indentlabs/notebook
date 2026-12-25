# Who an API or MCP request is acting for, and what it may touch, whichever way it
# authenticated: a personal access token from Settings > API tokens (ApiKey), an OAuth access
# token issued to a connected app like Claude or ChatGPT (Doorkeeper::AccessToken), or the
# site's own pages using the signed-in session.
#
# Scopes: "read" (view only) and "write" (view and edit). Agents and third-party apps can never
# delete; only the site itself and the official mobile app (a first-party OAuth app) can.
# Universe scope: which universes the user allowed (see UniverseScope).
class ApiCredential
  attr_reader :user, :scopes, :api_key, :oauth_token, :universe_scope

  def self.authenticate(raw_token)
    return nil if raw_token.blank?

    if raw_token.start_with?(ApiKey::TOKEN_PREFIX)
      api_key = ApiKey.authenticate(raw_token)
      return api_key && new(user: api_key.user, scopes: api_key.scope_list, api_key: api_key,
                            universe_scope: api_key.universe_scope_object)
    end

    oauth_token = Doorkeeper::AccessToken.by_token(raw_token)
    return nil unless oauth_token&.accessible?

    user = User.find_by(id: oauth_token.resource_owner_id)
    user && new(user: user, scopes: oauth_token.scopes.to_a.map(&:to_s), oauth_token: oauth_token,
                universe_scope: UniverseScope.parse(oauth_token.universe_scope))
  end

  # The site's own JavaScript, using the signed-in session: no extra limits.
  def self.session(user)
    new(user: user, scopes: ApiKey::SCOPES, session: true)
  end

  def initialize(user:, scopes:, api_key: nil, oauth_token: nil, universe_scope: UniverseScope.everything, session: false)
    @user           = user
    @scopes         = scopes
    @api_key        = api_key
    @oauth_token    = oauth_token
    @universe_scope = universe_scope
    @session        = session
  end

  def session?
    @session
  end

  def allows?(scope)
    scopes.include?(scope.to_s)
  end

  def can_write?
    allows?(:write)
  end

  # The official Notebook.ai mobile app (see oauth_applications.first_party)
  def first_party?
    oauth_application&.first_party? || false
  end

  # Moving pages to the trash and deleting template fields. Never for personal access tokens
  # or third-party apps, so an AI assistant can't delete anything.
  def can_delete?
    session? || (first_party? && can_write?)
  end

  # Whether a page, document or universe is inside the universes this credential may use
  def covers?(record)
    universe_scope.covers_record?(record)
  end

  def covers_universe_id?(universe_id)
    universe_scope.covers?(universe_id)
  end

  def apply_scope(relation)
    universe_scope.apply(relation)
  end

  # A connection limited to some universes keeps access to the universes it creates, so an
  # assistant can start a new world and keep working in it without seeing the user's others.
  def grant_universe!(universe)
    return if session? || universe_scope.covers_record?(universe)

    @universe_scope = universe_scope.with_universe(universe.id)
    (api_key || oauth_token)&.update_column(:universe_scope, @universe_scope.to_s)
  end

  def oauth_application
    oauth_token&.application
  end

  # Identifies the token or connected app for usage counting (ApiUsageDay). OAuth tokens rotate
  # every hour, so a connected app is counted by application (and user), not by token.
  def connection_key
    return "key:#{api_key.id}" if api_key
    return "app:#{oauth_token.application_id}" if oauth_token

    nil
  end

  def track_request!
    ApiUsageDay.track_request!(self) if connection_key
  end

  def track_write!
    ApiUsageDay.track_write!(self) if connection_key
  end
end
