require 'test_helper'

# The website's notifications, for the mobile app
class Api::V1::NotificationsApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    mobile = Doorkeeper::Application.create!(name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
                                             scopes: 'read write', confidential: false, first_party: true)
    @token = Doorkeeper::AccessToken.create!(application: mobile, resource_owner_id: @user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  test 'lists notifications newest first with plain text, safe markup and absolute links' do
    old = @user.notifications.create!(message_html: '<span class="blue-text">Ana</span> followed you', happened_at: 2.days.ago, passthrough_link: '/users/2')
    new = @user.notifications.create!(message_html: '<script>alert(1)</script><strong>Your analysis</strong> is ready', happened_at: 1.hour.ago,
                                      passthrough_link: 'https://www.notebook.ai/documents/1/analysis', viewed_at: Time.current)
    @other.notifications.create!(message_html: 'Not yours', happened_at: Time.current)

    get '/api/v1/notifications', headers: headers
    assert_response :success
    assert_equal [new.id, old.id], json['notifications'].map { |n| n['id'] }
    first = json['notifications'].first
    assert_equal 'Your analysis is ready', first['message']
    refute_includes first['message_html'], 'script'
    assert_equal 'https://www.notebook.ai/documents/1/analysis', first['url']
    assert_match %r{\Ahttps?://[^/]+/users/2\z}, json['notifications'].last['url']
    assert_equal 1, json['unread_count']
    refute json['has_more']
  end

  test 'marks one or all read' do
    one = @user.notifications.create!(message_html: 'One', happened_at: Time.current)
    @user.notifications.create!(message_html: 'Two', happened_at: Time.current)
    theirs = @other.notifications.create!(message_html: 'Theirs', happened_at: Time.current)

    post "/api/v1/notifications/#{one.id}/read", headers: headers
    assert_response :success
    assert one.reload.viewed_at
    assert_equal 1, json['unread_count']

    post "/api/v1/notifications/#{theirs.id}/read", headers: headers
    assert_response :not_found

    post '/api/v1/notifications/read_all', headers: headers
    assert_response :success
    assert_equal 0, @user.notifications.where(viewed_at: nil).count
    assert_nil theirs.reload.viewed_at
  end

  test 'personal access tokens and other apps cannot read notifications' do
    app   = Doorkeeper::Application.create!(name: 'Other', uid: 'other', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: false)
    token = Doorkeeper::AccessToken.create!(application: app, resource_owner_id: @user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
    get '/api/v1/notifications', headers: headers(token)
    assert_response :forbidden

    get '/api/v1/notifications', headers: { 'Accept' => 'application/json' }
    assert_response :unauthorized
    get '/api/v1/templates/Character/reset', headers: { 'Accept' => 'application/json' }
    assert_response :unauthorized
  end
end
