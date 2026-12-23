require 'test_helper'

class Api::V1::PagesApiTest < ActionDispatch::IntegrationTest
  setup do
    @user     = users(:one)
    @other    = users(:two)
    @writer   = @user.api_keys.create!(name: 'Writer', scopes: 'read write').plaintext_token
    @reader   = @user.api_keys.create!(name: 'Reader').plaintext_token
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
  end

  def headers(token = @writer)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  def field_value(body, label)
    body['categories'].flat_map { |c| c['fields'] }.detect { |f| f['label'] == label }&.fetch('value')
  end

  test "me describes the token's user" do
    get '/api/v1/me', headers: headers

    assert_response :success
    assert_equal @user.id, json['id']
    assert_equal %w[read write], json['token_scopes']
    assert json['content_types'].any? { |t| t['type'] == 'Character' && t['can_create'] }
    assert_equal @user.can_publish?, json['can_publish']
  end

  test "schema lists the user's fields for a type" do
    get '/api/v1/schema/characters', headers: headers

    assert_response :success
    labels = json['categories'].flat_map { |c| c['fields'] }.map { |f| f['label'] }
    assert_includes labels, 'Name'
  end

  test "unknown content types are a 404" do
    get '/api/v1/pages/dragons', headers: headers

    assert_response :not_found
    assert_equal 'unknown_content_type', json['code']
  end

  test "creating a page with field values" do
    post '/api/v1/pages/character', headers: headers, as: :json,
         params: { name: 'Mira Voss', universe_id: @universe.id, fields: { 'Role' => 'Smuggler', 'Tags' => %w[crew pilot] } }

    assert_response :created
    character = Character.find(json['id'])
    assert_equal 'Mira Voss', character.name
    assert_equal @universe.id, character.universe_id
    assert_equal @user, character.user
    assert_equal 'Smuggler', field_value(json, 'Role')
    assert_equal 'Mira Voss', field_value(json, 'Name')
    assert_equal %w[crew pilot], character.page_tags.pluck(:tag).sort
  end

  test "listing pages filters by universe and name, with paging" do
    Character.create!(user: @user, name: 'Mira Voss', universe: @universe)
    Character.create!(user: @user, name: 'Tobin Ash', universe: @universe)

    get "/api/v1/pages/characters?universe_id=#{@universe.id}&q=mira", headers: headers

    assert_response :success
    assert_equal ['Mira Voss'], json['data'].map { |p| p['name'] }
    assert_equal 1, json['meta']['total']
    assert_equal({ 'id' => @universe.id, 'name' => 'Eldoria' }, json['data'].first['universe'])
  end

  test "listing doesn't include other people's pages" do
    get '/api/v1/pages/characters?per_page=100', headers: headers

    refute_includes json['data'].map { |p| p['id'] }, characters(:two).id
  end

  test "updating fields by label, and linking pages" do
    character = Character.create!(user: @user, name: 'Mira Voss')
    location  = Location.create!(user: @user, name: 'Port Kessel')

    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json,
          params: { name: 'Mira Voss-Kessel', fields: { 'role' => 'Captain' } }
    assert_response :success
    assert_equal 'Mira Voss-Kessel', character.reload.name
    assert_equal 'Captain', field_value(json, 'Role')

    link_field = PageWriter.new(character, user: @user).fields.detect { |f| f.field_type == 'link' }
    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json,
          params: { fields: { link_field.label => ["Location-#{location.id}"] } }
    assert_response :success
    assert character.outgoing_page_references.where(referenced_page_type: 'Location', referenced_page_id: location.id).exists?
  end

  test "an unknown field name is a 422 and saves nothing" do
    character = Character.create!(user: @user, name: 'Mira Voss')

    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json,
          params: { fields: { 'Role' => 'Captain', 'Favourite colour' => 'Blue' } }

    assert_response :unprocessable_entity
    assert_equal 'invalid_field', json['code']
    assert_nil Attribute.find_by(entity: character, value: 'Captain')
  end

  test "can't link to a page you can't see" do
    character = Character.create!(user: @user, name: 'Mira Voss')
    secret    = Location.create!(user: @other, name: 'Hidden base', privacy: 'private')
    link_field = PageWriter.new(character, user: @user).fields.detect { |f| f.field_type == 'link' }

    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json,
          params: { fields: { link_field.label => ["Location-#{secret.id}"] } }

    assert_response :unprocessable_entity
  end

  test "can't read, edit or delete someone else's private page" do
    secret = Character.create!(user: @other, name: 'Secret', privacy: 'private')

    get "/api/v1/pages/characters/#{secret.id}", headers: headers
    assert_response :not_found

    patch "/api/v1/pages/characters/#{secret.id}", headers: headers, as: :json, params: { name: 'Mine now' }
    assert_response :not_found

    delete "/api/v1/pages/characters/#{secret.id}", headers: headers
    assert_response :not_found
    assert_equal 'Secret', secret.reload.name
  end

  test "can read but not edit someone else's public page" do
    get "/api/v1/pages/characters/#{characters(:two).id}", headers: headers
    assert_response :success

    patch "/api/v1/pages/characters/#{characters(:two).id}", headers: headers, as: :json, params: { name: 'Mine now' }
    assert_response :forbidden
  end

  test "tokens can't delete pages" do
    character = Character.create!(user: @user, name: 'Mira Voss')

    delete "/api/v1/pages/characters/#{character.id}", headers: headers

    assert_response :forbidden
    assert Character.find_by(id: character.id)
  end

  test "a read-only token can't create pages" do
    assert_no_difference -> { Character.count } do
      post '/api/v1/pages/characters', headers: headers(@reader), as: :json, params: { name: 'Nope' }
    end
    assert_response :forbidden
  end

  test "can't move a page into someone else's universe" do
    theirs    = Universe.create!(user: @other, name: 'Theirs', privacy: 'private')
    character = Character.create!(user: @user, name: 'Mira Voss')

    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json, params: { universe_id: theirs.id }

    assert_response :forbidden
    assert_nil character.reload.universe_id
  end

  test "a token limited to one universe only sees and writes there" do
    elsewhere = Universe.create!(user: @user, name: 'Elsewhere', privacy: 'private')
    inside    = Character.create!(user: @user, name: 'Inside', universe: @universe)
    outside   = Character.create!(user: @user, name: 'Outside', universe: elsewhere)
    loose     = Character.create!(user: @user, name: 'Loose')
    token     = @user.api_keys.create!(name: 'Eldoria only', scopes: 'read write', universe_scope: @universe.id.to_s).plaintext_token

    get '/api/v1/pages/characters', headers: headers(token)
    names = json['data'].map { |p| p['name'] }
    assert_includes names, 'Inside'
    refute_includes names, 'Outside'
    refute_includes names, 'Loose'

    get "/api/v1/pages/characters/#{outside.id}", headers: headers(token)
    assert_response :not_found
    get "/api/v1/pages/characters/#{loose.id}", headers: headers(token)
    assert_response :not_found

    patch "/api/v1/pages/characters/#{inside.id}", headers: headers(token), as: :json, params: { universe_id: elsewhere.id }
    assert_response :forbidden
    assert_equal @universe.id, inside.reload.universe_id

    post '/api/v1/pages/characters', headers: headers(token), as: :json, params: { name: 'Stray' }
    assert_response :forbidden
    @user.update!(selected_billing_plan_id: 4) # Premium, which creating universes needs
    post '/api/v1/pages/universes', headers: headers(token), as: :json, params: { name: 'New world' }
    assert_response :created
    new_world = json['id']
    assert_equal [@universe.id, new_world].sort.join(' '), ApiKey.find_by(name: 'Eldoria only').universe_scope
    post '/api/v1/pages/characters', headers: headers(token), as: :json, params: { name: 'Settler', universe_id: new_world }
    assert_response :created
    get '/api/v1/pages/universes', headers: headers(token)
    assert_equal [@universe.id, new_world].sort, json['data'].map { |u| u['id'] }.sort
    post '/api/v1/pages/characters', headers: headers(token), as: :json, params: { name: 'Welcome', universe_id: @universe.id }
    assert_response :created

    get '/api/v1/me', headers: headers(token)
    assert_equal 'Eldoria and New world', json['universes']
  end

  test "writes are logged in the activity log" do
    character = Character.create!(user: @user, name: 'Mira Voss')
    api_key   = @user.api_keys.find_by(name: 'Writer')

    assert_difference -> { api_key.api_activities.count }, 1 do
      patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json, params: { name: 'Mira Vale' }
    end
    activity = api_key.api_activities.last
    assert_equal 'update_page', activity.action
    assert_equal 'Mira Vale', activity.subject_name
  end

  test "daily limits return 429 with a message and Retry-After" do
    api_key = @user.api_keys.find_by(name: 'Writer')
    character = Character.create!(user: @user, name: 'Mira Voss')
    ApiUsageDay.create!(user: @user, api_key: api_key, connection_key: "key:#{api_key.id}", day: ApiUsageDay.today,
                        writes: ApiUsageDay::DAILY_WRITES)

    patch "/api/v1/pages/characters/#{character.id}", headers: headers, as: :json, params: { name: 'Mira Vale' }
    assert_response :too_many_requests
    assert_equal 'rate_limited', json['code']
    assert_match(/midnight UTC/, json['error'])
    assert response.headers['Retry-After'].to_i.positive?

    get "/api/v1/pages/characters/#{character.id}", headers: headers
    assert_response :success

    ApiUsageDay.find_by(connection_key: "key:#{api_key.id}").update!(requests: ApiUsageDay::DAILY_REQUESTS)
    get "/api/v1/pages/characters/#{character.id}", headers: headers
    assert_response :too_many_requests
  end

  test "each token request is counted once" do
    get '/api/v1/me', headers: headers
    get '/api/v1/me', headers: headers

    assert_equal 2, ApiUsageDay.find_by(connection_key: "key:#{@user.api_keys.find_by(name: 'Writer').id}").requests
  end

  test "bursts get a JSON 429 that says how long to wait" do
    req = Rack::Attack::Request.new(Rack::MockRequest.env_for('/mcp', method: 'POST'))
    req.env['rack.attack.matched']    = 'api/token'
    req.env['rack.attack.match_data'] = { limit: 600, period: 300, epoch_time: 1_000_000_100 }

    status, headers, body = Rack::Attack.throttled_responder.call(req)
    assert_equal 429, status
    assert_equal '100', headers['Retry-After']
    assert_match(/600 requests every 5 minutes/, JSON.parse(body.first).dig('error', 'message'))
  end
end
