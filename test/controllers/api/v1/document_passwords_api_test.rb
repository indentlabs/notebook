require 'test_helper'

# Document passwords from the mobile app (docs/mobile_sync.md, "Document passwords")
class Api::V1::DocumentPasswordsApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @token    = token_for(@user, @mobile_client)
    @document = Document.create!(user: @user, title: 'Secret chapter', body: '<p>Shh</p>', privacy: 'private')
    @document.update_column(:uuid, SecureRandom.uuid) if @document.uuid.blank?
  end

  def token_for(user, app)
    Doorkeeper::AccessToken.create!(application: app, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  test 'the owner protects a document with a password, by uuid' do
    patch "/api/v1/documents/#{@document.uuid}/password", params: { password: 'open sesame' }, headers: headers, as: :json
    assert_response :success
    assert_equal 'password', json['privacy']
    assert_equal 'password', json.dig('document', 'privacy')
    assert_equal @document.uuid, json.dig('document', 'uuid')
    assert_nil json['document']['document_password_digest']
    assert @document.reload.authenticate_document_password('open sesame')
  end

  test 'changing the password replaces the old one' do
    @document.protect_with_password('first one')
    patch "/api/v1/documents/#{@document.id}/password", params: { password: 'second one' }, headers: headers, as: :json
    assert_response :success
    @document.reload
    assert @document.authenticate_document_password('second one')
    refute @document.authenticate_document_password('first one')
  end

  test 'a short password is refused with the reason' do
    patch "/api/v1/documents/#{@document.uuid}/password", params: { password: 'abc' }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal 'invalid_password', json['code']
    assert_match(/at least 5/, json['error'])
    assert_equal 'private', @document.reload.privacy
  end

  test 'removing the password sets the chosen privacy' do
    @document.protect_with_password('open sesame')
    delete "/api/v1/documents/#{@document.uuid}/password", params: { privacy: 'public' }, headers: headers, as: :json
    assert_response :success
    assert_equal 'public', @document.reload.privacy
    assert_nil @document.document_password_digest

    delete "/api/v1/documents/#{@document.uuid}/password", params: { privacy: 'password' }, headers: headers, as: :json
    assert_response :unprocessable_entity
  end

  test 'the new privacy reaches devices through pull' do
    get '/api/v1/sync/pull', params: { cursor: 0 }, headers: headers
    cursor = json['cursor']
    patch "/api/v1/documents/#{@document.uuid}/password", params: { password: 'open sesame' }, headers: headers, as: :json
    get '/api/v1/sync/pull', params: { cursor: cursor }, headers: headers
    row = json.dig('changes', 'documents').detect { |d| d['uuid'] == @document.uuid }
    assert_equal 'password', row['privacy']
    refute row.key?('document_password_digest')
  end

  test 'pushing a privacy removes the password, and pushing "password" is refused' do
    @document.protect_with_password('open sesame')
    post '/api/v1/sync/push', params: { mutations: [
      { id: SecureRandom.uuid, collection: 'documents', op: 'upsert', uuid: @document.uuid, data: { privacy: 'password' } }
    ] }, headers: headers, as: :json
    assert_equal 'rejected', json['results'][0]['status']
    assert_equal 'password', @document.reload.privacy

    post '/api/v1/sync/push', params: { mutations: [
      { id: SecureRandom.uuid, collection: 'documents', op: 'upsert', uuid: @document.uuid, data: { privacy: 'private' } }
    ] }, headers: headers, as: :json
    assert_equal 'applied', json['results'][0]['status']
    assert_equal 'private', @document.reload.privacy
  end

  test "others can't protect a document, even contributors" do
    universe = Universe.create!(user: @user, name: 'Shared')
    Contributor.create!(universe: universe, user: @other, email: @other.email)
    @document.update!(universe: universe)
    patch "/api/v1/documents/#{@document.uuid}/password", params: { password: 'open sesame' }, headers: headers(token_for(@other, @mobile_client)), as: :json
    assert_response :not_found
    assert_equal 'private', @document.reload.privacy
  end

  test 'third-party tokens cannot change passwords' do
    app = Doorkeeper::Application.create!(name: 'Other app', uid: 'other-app', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: true)
    patch "/api/v1/documents/#{@document.uuid}/password", params: { password: 'open sesame' }, headers: headers(token_for(@user, app)), as: :json
    assert_response :forbidden
    assert_equal 'first_party_only', json['code']
  end
end
