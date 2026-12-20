require 'test_helper'
require 'rake'

# The official mobile app signs in with OAuth like any connector, but as a first-party client:
# no consent screen, every universe, and it may delete pages.
class MobileAppOauthTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  CALLBACK = 'notebookai://oauth/callback'.freeze

  setup do
    @user = users(:one)
    Rack::Attack.reset!
    Rails.application.load_tasks unless Rake::Task.task_defined?('oauth:mobile_app')
    Rake::Task['oauth:mobile_app'].reenable
    capture_io { Rake::Task['oauth:mobile_app'].invoke }
    @mobile_client = Doorkeeper::Application.find_by!(uid: 'notebook-mobile')
  end

  def pkce_pair
    verifier = SecureRandom.urlsafe_base64(48)
    [verifier, Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)]
  end

  def sign_in_with_app
    verifier, challenge = pkce_pair
    sign_in @user
    get '/oauth/authorize', params: {
      client_id: @mobile_client.uid, redirect_uri: CALLBACK, response_type: 'code', scope: 'read write',
      state: 'abc', code_challenge: challenge, code_challenge_method: 'S256', universe_scope: '999'
    }
    assert_response :redirect
    location = URI.parse(response.location)
    assert_equal 'notebookai', location.scheme
    code = Rack::Utils.parse_query(location.query).fetch('code')

    post '/oauth/token', params: {
      grant_type: 'authorization_code', code: code, redirect_uri: CALLBACK,
      client_id: @mobile_client.uid, code_verifier: verifier
    }
    assert_response :success
    JSON.parse(response.body)
  end

  test "the rake task creates a public, first-party client" do
    assert @mobile_client.first_party?
    refute @mobile_client.confidential?
    assert_equal 'read write', @mobile_client.scopes.to_s
  end

  test "signing in skips the consent screen and reaches every universe" do
    tokens = sign_in_with_app

    assert_equal 'read write', tokens['scope']
    assert tokens['refresh_token'].present?
    token = Doorkeeper::AccessToken.by_token(tokens['access_token'])
    assert UniverseScope.parse(token.universe_scope).everything?
  end

  test "the app can move pages to the trash" do
    character = Character.create!(user: @user, name: 'Doomed')
    tokens = sign_in_with_app

    delete "/api/v1/pages/character/#{character.id}", headers: { 'Authorization' => "Bearer #{tokens['access_token']}" }

    assert_response :success
    assert Character.with_deleted.find(character.id).deleted?
  end

  test "personal access tokens still can't delete" do
    character = Character.create!(user: @user, name: 'Safe')
    token = @user.api_keys.create!(name: 'Writer', scopes: 'read write').plaintext_token

    delete "/api/v1/pages/character/#{character.id}", headers: { 'Authorization' => "Bearer #{token}" }

    assert_response :forbidden
    refute Character.with_deleted.find(character.id).deleted?
  end

  test "a client metadata document can't take over a registered app's client id" do
    assert_raises(OauthClientRegistration::Invalid) do
      OauthClientRegistration.application_for_metadata_document!(@mobile_client.uid)
    end
  end
end
