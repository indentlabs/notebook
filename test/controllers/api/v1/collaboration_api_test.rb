require 'test_helper'

# Universe collaboration for the mobile app (docs/mobile_sync.md, "Collaboration")
class Api::V1::CollaborationApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
  end

  def token_for(user, application: @mobile_client)
    Doorkeeper::AccessToken.create!(application: application, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(user = @user, application: @mobile_client)
    { 'Authorization' => "Bearer #{token_for(user, application: application)}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  test 'lists universes I share and ones shared with me, with their people' do
    Contributor.create!(universe: @universe, user: @other, email: @other.email)
    Contributor.create!(universe: @universe, email: 'pending@example.com')
    theirs = Universe.create!(user: @other, name: 'Aster', privacy: 'private')
    Contributor.create!(universe: theirs, user: @user, email: @user.email)
    Contributor.create!(universe: theirs, email: 'secret@example.com')
    Universe.create!(user: @user, name: 'Alone', privacy: 'private')

    get '/api/v1/collaboration', headers: headers
    assert_response :success

    universes = json['universes']
    assert_equal %w[Eldoria Aster], universes.map { |u| u['name'] }

    mine = universes.first
    assert_equal 'owner', mine['role']
    assert_equal @universe.reload.uuid, mine['uuid']
    assert_equal @user.id, mine['owner']['id']
    assert_equal 2, mine['contributors'].size
    assert_equal @other.display_name, mine['contributors'].first['user']['name']
    assert_nil mine['contributors'].first['email']
    assert_equal 'pending@example.com', mine['contributors'].last['email']
    assert mine['contributors'].last['pending']

    shared = universes.last
    assert_equal 'contributor', shared['role']
    assert_equal @other.id, shared['owner']['id']
    assert_equal 1, shared['contributors'].size, "others' pending invites aren't shown"
    assert shared['contributors'].first['you']
  end

  test 'the owner invites an existing user, who is added at once' do
    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: @other.email.upcase }, headers: headers, as: :json
    assert_response :created
    assert_equal false, json['contributor']['pending']
    assert_equal @other.id, json['contributor']['user']['id']
    assert Contributor.exists?(universe: @universe, user: @other)
    assert @other.notifications.where(reference_code: 'invitation-to-contribute').exists?
  end

  test 'inviting an address without an account leaves the invite pending' do
    post "/api/v1/universes/#{@universe.id}/contributors", params: { email: 'new.person@example.com' }, headers: headers, as: :json
    assert_response :created
    assert json['contributor']['pending']
    assert_equal 'new.person@example.com', json['contributor']['email']
  end

  test 'invites are checked' do
    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: 'nope' }, headers: headers, as: :json
    assert_equal 'invalid_email', json['code']

    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: @user.email }, headers: headers, as: :json
    assert_equal 'own_universe', json['code']

    Contributor.create!(universe: @universe, user: @other, email: @other.email)
    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: @other.email }, headers: headers, as: :json
    assert_equal 'already_contributor', json['code']
  end

  test 'only the owner can invite' do
    Contributor.create!(universe: @universe, user: @other, email: @other.email)
    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: 'friend@example.com' }, headers: headers(@other), as: :json
    assert_response :forbidden
  end

  test "strangers can't see or invite to a universe" do
    stranger = User.create!(email: 'stranger@example.com', password: 'password123', name: 'Stranger')
    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: 'friend@example.com' }, headers: headers(stranger), as: :json
    assert_response :not_found
  end

  test 'third-party apps can read but not manage contributors' do
    app = Doorkeeper::Application.create!(name: 'Other app', uid: 'other-app', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: true)
    get '/api/v1/collaboration', headers: headers(@user, application: app)
    assert_response :success

    post "/api/v1/universes/#{@universe.uuid}/contributors", params: { email: 'friend@example.com' }, headers: headers(@user, application: app), as: :json
    assert_response :forbidden
    assert_equal 'first_party_only', json['code']
  end

  test 'the owner removes a contributor, who loses the universe on their devices' do
    contributor = Contributor.create!(universe: @universe, user: @other, email: @other.email)
    delete "/api/v1/contributors/#{contributor.id}", headers: headers
    assert_response :success
    assert_equal false, json['left']
    assert_not Contributor.exists?(contributor.id)
    assert SyncTombstone.where(user_id: @other.id, collection: 'pages', reason: 'access_lost').exists?
    assert @other.notifications.where(reference_code: 'contributor-removed').exists?
  end

  test 'a contributor can leave but not remove others' do
    mine  = Contributor.create!(universe: @universe, user: @other, email: @other.email)
    third = Contributor.create!(universe: @universe, email: 'third@example.com')

    delete "/api/v1/contributors/#{third.id}", headers: headers(@other)
    assert_response :forbidden

    delete "/api/v1/contributors/#{mine.id}", headers: headers(@other)
    assert_response :success
    assert json['left']
    assert @user.notifications.where(reference_code: 'contributor-left').exists?
  end

  test 'resending works only for pending invites' do
    pending  = Contributor.create!(universe: @universe, email: 'pending@example.com')
    accepted = Contributor.create!(universe: @universe, user: @other, email: @other.email)

    post "/api/v1/contributors/#{pending.id}/resend", headers: headers
    assert_response :success

    post "/api/v1/contributors/#{accepted.id}/resend", headers: headers
    assert_equal 'already_accepted', json['code']
  end

  test 'an invite link can be looked at and accepted from the app' do
    invite = Contributor.create!(universe: @universe, email: 'new.person@example.com')
    token  = invite.invite_token

    get '/api/v1/universe_invite', params: { token: token }, headers: headers(@other)
    assert_response :success
    assert_equal 'pending', json['invite']['status']
    assert_equal 'Eldoria', json['invite']['universe']['name']
    assert_equal @user.id, json['invite']['owner']['id']

    post '/api/v1/universe_invite/accept', params: { token: token }, headers: headers(@other), as: :json
    assert_response :success
    assert_equal 'accepted', json['invite']['status']
    assert_equal @other.id, invite.reload.user_id

    post '/api/v1/universe_invite/accept', params: { token: token }, headers: headers(@other), as: :json
    assert_equal 'invite_invalid', json['code']
  end

  test "the owner opening their own invite link doesn't accept it" do
    invite = Contributor.create!(universe: @universe, email: 'new.person@example.com')
    post '/api/v1/universe_invite/accept', params: { token: invite.invite_token }, headers: headers, as: :json
    assert_response :success
    assert_equal 'own_universe', json['invite']['status']
    assert invite.reload.pending?
  end

  test 'bad invite tokens are refused' do
    get '/api/v1/universe_invite', params: { token: 'garbage' }, headers: headers(@other)
    assert_response :not_found
    assert_equal 'invite_invalid', json['code']
  end
end
