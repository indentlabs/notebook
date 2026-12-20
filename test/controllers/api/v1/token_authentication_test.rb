require 'test_helper'

class Api::V1::TokenAuthenticationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user    = users(:one)
    @api_key = @user.api_keys.create!(name: 'Test token')
    @token   = @api_key.plaintext_token
  end

  def bearer(token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  test "a valid token reads the owner's pages" do
    get '/api/v1/characters', headers: bearer(@token)

    assert_response :success
    assert_includes JSON.parse(response.body).map { |page| page['id'] }, characters(:one).id
  end

  test "a valid token reads a single page" do
    get "/api/v1/character/#{characters(:one).id}", headers: bearer(@token)

    assert_response :success
    assert_equal characters(:one).name, JSON.parse(response.body)['name']
  end

  test "token requests are logged against the token" do
    assert_difference -> { ApiRequest.where(api_key: @api_key).count }, 1 do
      get '/api/v1/characters', headers: bearer(@token)
    end
  end

  test "an unknown token is rejected even with a signed-in session" do
    sign_in @user
    get '/api/v1/characters', headers: bearer("#{ApiKey::TOKEN_PREFIX}bogus")

    assert_response :unauthorized
    assert_equal 'invalid_token', JSON.parse(response.body)['code']
  end

  test "a revoked token is rejected" do
    @api_key.revoke!
    get '/api/v1/characters', headers: bearer(@token)

    assert_response :unauthorized
  end

  test "no token and no session is rejected" do
    get '/api/v1/characters', headers: { 'Accept' => 'application/json' }

    assert_response :unauthorized
  end

  test "tokens in query params are ignored" do
    get "/api/v1/characters?authorization_token=#{@token}&access_token=#{@token}", headers: { 'Accept' => 'application/json' }

    assert_response :unauthorized
  end

  test "the signed-in session still works for the site's own pages" do
    sign_in @user
    get "/api/v1/character/#{characters(:one).id}", headers: { 'Accept' => 'application/json' }

    assert_response :success
  end

  test "a missing page is a 404" do
    get '/api/v1/character/999999', headers: bearer(@token)

    assert_response :not_found
  end

  test "a read-only token can't make changes" do
    put '/api/v1/content/sort', headers: bearer(@token),
        params: { sortable_class: 'AttributeCategory', content_id: 1, intended_position: 0 }

    assert_response :forbidden
    assert_equal 'insufficient_scope', JSON.parse(response.body)['code']
  end

  test "token requests are rate limited per token with a JSON 429" do
    api_env   = Rack::MockRequest.env_for('/api/v1/characters', 'HTTP_AUTHORIZATION' => "Bearer #{@token}")
    page_env  = Rack::MockRequest.env_for('/plan/characters',   'HTTP_AUTHORIZATION' => "Bearer #{@token}")
    plain_env = Rack::MockRequest.env_for('/api/v1/characters')

    assert_equal ApiKey.digest(@token), Rack::Attack.api_token_key(Rack::Attack::Request.new(api_env))
    assert_nil Rack::Attack.api_token_key(Rack::Attack::Request.new(page_env))
    assert_nil Rack::Attack.api_token_key(Rack::Attack::Request.new(plain_env))

    api_env['rack.attack.matched'] = 'api/token'
    status, headers, body = Rack::Attack.throttled_responder.call(Rack::Attack::Request.new(api_env))
    assert_equal 429, status
    assert headers['Retry-After'].present?
    assert_equal 'rate_limited', JSON.parse(body.join)['code']
  end
end
