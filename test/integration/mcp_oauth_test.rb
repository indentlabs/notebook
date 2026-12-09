require 'test_helper'
require 'minitest/mock'

# The sign-in flow Claude and ChatGPT connectors use: discover the authorization server from
# the MCP server's 401, register, get the user's consent, exchange the code (PKCE), call /mcp.
class McpOauthTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  CLAUDE_CALLBACK = 'https://claude.ai/api/mcp/auth_callback'.freeze

  setup do
    @user = users(:one)
    Rack::Attack.reset!
  end

  def pkce_pair
    verifier  = SecureRandom.urlsafe_base64(48)
    challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)
    [verifier, challenge]
  end

  def register(redirect_uris: [CLAUDE_CALLBACK], auth_method: 'none', name: 'Claude')
    post '/oauth/register', as: :json, params: {
      client_name: name, redirect_uris: redirect_uris, token_endpoint_auth_method: auth_method,
      grant_types: %w[authorization_code refresh_token], response_types: ['code']
    }
    assert_response :created
    JSON.parse(response.body)
  end

  def authorize_params(client_id, challenge, redirect_uri: CLAUDE_CALLBACK)
    {
      client_id: client_id, redirect_uri: redirect_uri, response_type: 'code', scope: 'read write',
      state: 'xyz', code_challenge: challenge, code_challenge_method: 'S256',
      resource: 'http://www.example.com/mcp'
    }
  end

  # Signs in, approves on the consent screen, and returns the authorization code
  def approve(client_id, challenge, redirect_uri: CLAUDE_CALLBACK, access: 'edit', choices: {})
    sign_in @user
    get '/oauth/authorize', params: authorize_params(client_id, challenge, redirect_uri: redirect_uri)
    assert_response :success
    assert_select '#oauth-permissions input[name=access]', 2
    assert_select '#oauth-permissions input[name=access][value=view][checked]'
    @consent_html = response.body

    form = authorize_params(client_id, challenge, redirect_uri: redirect_uri).except(:resource)
    form = form.merge(requested_scope: form[:scope], access: access).merge(choices)
    post '/oauth/authorize', params: form
    location = URI.parse(response.location)
    assert_equal URI.parse(redirect_uri).host, location.host
    query = Rack::Utils.parse_query(location.query)
    assert_equal 'xyz', query['state']
    query.fetch('code')
  end

  def exchange(client_id, code, verifier, redirect_uri: CLAUDE_CALLBACK)
    post '/oauth/token', params: {
      grant_type: 'authorization_code', code: code, redirect_uri: redirect_uri,
      client_id: client_id, code_verifier: verifier, resource: 'http://www.example.com/mcp'
    }
    JSON.parse(response.body)
  end

  def mcp_tools(access_token)
    post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/list' }.to_json, headers: {
      'Authorization' => "Bearer #{access_token}", 'Content-Type' => 'application/json',
      'Accept' => 'application/json, text/event-stream', 'MCP-Protocol-Version' => '2025-06-18'
    }
    response
  end

  test "the MCP server's 401 points to discovery metadata" do
    post '/mcp', params: '{}', headers: { 'Content-Type' => 'application/json' }

    assert_response :unauthorized
    assert_includes response.headers['WWW-Authenticate'], 'resource_metadata="http://www.example.com/.well-known/oauth-protected-resource"'

    get '/.well-known/oauth-protected-resource'
    resource = JSON.parse(response.body)
    assert_equal 'http://www.example.com/mcp', resource['resource']
    assert_equal ['http://www.example.com'], resource['authorization_servers']

    get '/.well-known/oauth-protected-resource/mcp'
    assert_response :success

    get '/.well-known/oauth-authorization-server'
    server = JSON.parse(response.body)
    assert_equal 'http://www.example.com', server['issuer']
    assert_equal ['S256'], server['code_challenge_methods_supported']
    assert server['client_id_metadata_document_supported']
    assert_includes server['token_endpoint_auth_methods_supported'], 'none'
    assert_equal 'http://www.example.com/oauth/register', server['registration_endpoint']
  end

  test "full flow: register, consent, token, call MCP, refresh" do
    client   = register
    verifier, challenge = pkce_pair
    code     = approve(client['client_id'], challenge)
    tokens   = exchange(client['client_id'], code, verifier)

    assert_response :success
    assert tokens['access_token'].present?
    assert tokens['refresh_token'].present?
    assert_equal 'read write', tokens['scope']

    mcp_tools(tokens['access_token'])
    assert_response :success
    assert_includes response.body, 'create_page'

    post '/oauth/token', params: { grant_type: 'refresh_token', refresh_token: tokens['refresh_token'], client_id: client['client_id'] }
    assert_response :success
    refreshed = JSON.parse(response.body)
    refute_equal tokens['refresh_token'], refreshed['refresh_token']
    mcp_tools(refreshed['access_token'])
    assert_response :success
  end

  test "PKCE is required and checked" do
    client = register
    verifier, challenge = pkce_pair
    code = approve(client['client_id'], challenge)

    result = exchange(client['client_id'], code, 'wrong-verifier-' + verifier)
    assert_equal 'invalid_grant', result['error']
  end

  test "Claude Code's localhost redirect matches on any port" do
    client = register(redirect_uris: ['http://localhost/callback', 'http://127.0.0.1/callback'], name: 'Claude Code')
    verifier, challenge = pkce_pair

    code = approve(client['client_id'], challenge, redirect_uri: 'http://localhost:53682/callback')
    assert_includes @consent_html, 'oauth-loopback-warning'
    tokens = exchange(client['client_id'], code, verifier, redirect_uri: 'http://localhost:53682/callback')
    assert tokens['access_token'].present?, tokens.inspect
  end

  test "registration rejects unsafe redirect URIs" do
    post '/oauth/register', as: :json, params: { client_name: 'Evil', redirect_uris: ['http://evil.example.com/cb'] }

    assert_response :bad_request
    assert_equal 'invalid_client_metadata', JSON.parse(response.body)['error']
  end

  test "a client identified by a metadata document URL" do
    client_id = 'https://claude.ai/oauth/mcp-oauth-client-metadata'
    metadata  = {
      'client_id' => client_id, 'client_name' => 'Claude', 'redirect_uris' => [CLAUDE_CALLBACK],
      'token_endpoint_auth_method' => 'none', 'client_uri' => 'https://claude.ai'
    }

    OauthClientRegistration.stub(:fetch_metadata_document!, metadata) do
      verifier, challenge = pkce_pair
      code   = approve(client_id, challenge)
      assert_includes @consent_html, '<span id="oauth-client-name">Claude</span>'
      tokens = exchange(client_id, code, verifier)
      assert tokens['access_token'].present?, tokens.inspect
    end

    application = Doorkeeper::Application.find_by(uid: client_id)
    assert_equal 'metadata_document', application.registration_type
    refute application.confidential?
  end

  test "a metadata document must name itself" do
    client_id = 'https://evil.example.com/client.json'
    OauthClientRegistration.stub(:fetch_metadata_document!, { 'client_id' => 'https://claude.ai/x', 'redirect_uris' => [CLAUDE_CALLBACK] }) do
      sign_in @user
      get '/oauth/authorize', params: authorize_params(client_id, pkce_pair.last)
    end

    assert_response :bad_request
    assert_nil Doorkeeper::Application.find_by(uid: client_id)
  end

  test "metadata documents are only fetched from public addresses" do
    %w[127.0.0.1 10.1.2.3 192.168.0.1 169.254.169.254 100.64.0.1 ::1 fd00::1].each do |address|
      refute OauthClientRegistration.public_address?(IPAddr.new(address)), address
    end
    assert OauthClientRegistration.public_address?(IPAddr.new('160.79.104.10'))
  end

  test "tokens are only issued for this site" do
    client = register
    sign_in @user
    get '/oauth/authorize', params: authorize_params(client['client_id'], pkce_pair.last).merge(resource: 'https://other.example.com/mcp')

    assert_response :bad_request
    assert_equal 'invalid_target', JSON.parse(response.body)['error']
  end

  test "disconnecting an app revokes its access" do
    client = register
    verifier, challenge = pkce_pair
    tokens = exchange(client['client_id'], approve(client['client_id'], challenge), verifier)

    get api_tokens_path
    assert_select '#connected-apps', text: /Claude/

    application = Doorkeeper::Application.find_by(uid: client['client_id'])
    delete disconnect_app_api_tokens_path(id: application.id)

    mcp_tools(tokens['access_token'])
    assert_response :unauthorized
  end

  test "signed-out visitors sign in first and come back to the consent screen" do
    client = register
    get '/oauth/authorize', params: authorize_params(client['client_id'], pkce_pair.last)

    assert_redirected_to new_user_session_path
  end

  test "OAuth tokens work for the REST API too" do
    client = register
    verifier, challenge = pkce_pair
    tokens = exchange(client['client_id'], approve(client['client_id'], challenge), verifier)
    sign_out @user

    get '/api/v1/me', headers: { 'Authorization' => "Bearer #{tokens['access_token']}" }
    assert_response :success
    assert_equal @user.id, JSON.parse(response.body)['id']
  end

  test "view only is the default, and the chosen universes carry through to refreshed tokens" do
    eldoria   = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    elsewhere = Universe.create!(user: @user, name: 'Elsewhere', privacy: 'private')
    outside   = Character.create!(user: @user, name: 'Outside', universe: elsewhere)
    client    = register
    verifier, challenge = pkce_pair

    code = approve(client['client_id'], challenge, access: 'view',
                   choices: { universe_mode: 'some', universe_ids: [eldoria.id.to_s], include_unassigned: '0' })
    assert_includes @consent_html, 'Eldoria'
    tokens = exchange(client['client_id'], code, verifier)
    assert_equal 'read', tokens['scope']

    mcp_tools(tokens['access_token'])
    refute_includes response.body, 'create_page'

    post '/oauth/token', params: { grant_type: 'refresh_token', refresh_token: tokens['refresh_token'], client_id: client['client_id'] }
    refreshed = JSON.parse(response.body)
    assert_equal eldoria.id.to_s, Doorkeeper::AccessToken.by_token(refreshed['access_token']).universe_scope

    get "/api/v1/pages/characters/#{outside.id}", headers: { 'Authorization' => "Bearer #{refreshed['access_token']}" }
    assert_response :not_found
  end

  test "a client that only asked to read can't be given edit access" do
    client = register
    verifier, challenge = pkce_pair
    sign_in @user
    params = authorize_params(client['client_id'], challenge).merge(scope: 'read').except(:resource)
    get '/oauth/authorize', params: params
    assert_select '#oauth-permissions input[name=access]', 1

    post '/oauth/authorize', params: params.merge(requested_scope: 'read', access: 'edit')
    code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch('code')
    assert_equal 'read', exchange(client['client_id'], code, verifier)['scope']
  end
end
