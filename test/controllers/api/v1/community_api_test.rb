require 'test_helper'

# Public profiles, the Stream and page collections for the mobile app (docs/community_api.md)
class Api::V1::CommunityApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @alice = users(:one)
    @bob   = users(:two)
    @alice.update_columns(username: 'alice', bio: 'Writes sci-fi')
    @bob.update_columns(username: 'bob')
    @mobile = Doorkeeper::Application.create!(name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
                                              scopes: 'read write', confidential: false, first_party: true)
    @alice_token = token(@alice)
    @bob_token   = token(@bob)

    @world   = Universe.create!(user: @alice, name: 'Eldoria', privacy: 'public')
    @hero    = Character.create!(user: @alice, name: 'Mira', universe: @world, privacy: 'public')
    @secret  = Character.create!(user: @alice, name: 'Hidden', privacy: 'private')
  end

  def token(user, application: @mobile)
    Doorkeeper::AccessToken.create!(application: application, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = nil)
    base = { 'Accept' => 'application/json' }
    token ? base.merge('Authorization' => "Bearer #{token}") : base
  end

  def json
    JSON.parse(response.body)
  end

  # --- profiles ---

  test 'a profile is public, by id or username, and hides private pages' do
    get '/api/v1/community/users/alice', headers: headers
    assert_response :success
    assert_equal 'alice', json['user']['username']
    assert_equal 'Writes sci-fi', json['user']['bio']
    assert_equal @alice.characters.is_public.count, json['page_counts']['Character']
    assert_includes json['featured_universes'].map { |u| u['name'] }, 'Eldoria'

    get "/api/v1/community/users/#{@alice.id}/pages", params: { type: 'Character' }, headers: headers
    names = json['pages'].map { |p| p['name'] }
    assert_includes names, 'Mira'
    refute_includes names, 'Hidden'
    assert_equal 'Eldoria', json['pages'].detect { |p| p['name'] == 'Mira' }['universe']['name']

    ContentPageShare.create!(user: @alice, content_page: @hero, message: 'Meet Mira', shared_at: Time.current, privacy: 'public')
    get '/api/v1/community/users/alice/activity', headers: headers
    assert_response :success
    assert_equal 'Meet Mira', json['activity'].first['share']['message']

    timeline = Timeline.create!(user: @alice, name: 'Ages', privacy: 'public')
    get "/api/v1/community/pages/Timeline/#{timeline.id}", headers: headers
    assert_response :success
    assert_equal 'Ages', json['name']

    get '/api/v1/community/collections', headers: headers
    assert_response :success

    @alice.update_columns(private_profile: true)
    get '/api/v1/community/users/alice', headers: headers
    assert_response :not_found
    assert_equal 'profile_hidden', json['code']
  end

  test 'public pages open signed out; private ones do not' do
    get "/api/v1/community/pages/Character/#{@hero.id}", headers: headers
    assert_response :success
    assert_equal 'Mira', json['name']
    assert_equal 'alice', json['owner']['username']

    get "/api/v1/community/pages/Character/#{@secret.id}", headers: headers
    assert_response :not_found
    get "/api/v1/community/pages/Character/#{@secret.id}", headers: headers(@alice_token)
    assert_response :success
  end

  test 'following notifies, shows on both profiles and is undone by blocking' do
    post '/api/v1/community/users/alice/follow', headers: headers(@bob_token)
    assert_response :success
    assert json['user']['viewer']['following']
    assert_equal 1, @alice.reload.followers_count
    assert @alice.notifications.where(reference_code: 'followed-by-user').exists?

    get '/api/v1/community/users/alice/followers', headers: headers
    assert_equal ['bob'], json['users'].map { |u| u['username'] }

    post '/api/v1/community/users/bob/block', headers: headers(@alice_token)
    assert_response :success
    refute UserFollowing.exists?(user_id: @bob.id, followed_user_id: @alice.id)

    post '/api/v1/community/users/alice/follow', headers: headers(@bob_token)
    assert_response :forbidden

    post '/api/v1/community/users/alice/follow', headers: headers
    assert_response :unauthorized
  end

  test 'tags list public pages with the tag' do
    @hero.page_tags.create!(tag: 'Heroes', slug: 'heroes', user: @alice)
    @secret.page_tags.create!(tag: 'Heroes', slug: 'heroes', user: @alice)

    get '/api/v1/community/users/alice/tags/heroes', headers: headers
    assert_response :success
    assert_equal [['Character', ['Mira']]], json['groups'].map { |g| [g['type'], g['pages'].map { |p| p['name'] }] }

    get '/api/v1/community/users/alice/tags/nope', headers: headers
    assert_response :not_found
  end

  # --- the Stream ---

  test 'sharing a page puts it in followers\' Streams and comments notify the sharer' do
    post '/api/v1/community/users/alice/follow', headers: headers(@bob_token)
    mine = Location.create!(user: @alice, name: 'Harbor', privacy: 'private')
    mine.reload

    post '/api/v1/community/shares', params: { page: "Location-#{mine.uuid || mine.id}", message: 'New place!' }, headers: headers(@alice_token), as: :json
    assert_response :created, response.body
    share_id = json['share']['id']
    assert_equal 'public', mine.reload.privacy, 'sharing your own page publishes it'

    get '/api/v1/community/stream', headers: headers(@bob_token)
    assert_response :success
    assert_equal share_id, json['shares'].first['id']
    assert_equal 'Harbor', json['shares'].first['page']['name']
    assert(json['shares'].all? { |s| [@alice.id, @bob.id].include?(s['user']['id']) }, 'only people Bob follows, and Bob')

    post "/api/v1/community/shares/#{share_id}/comments", params: { message: 'Love it' }, headers: headers(@bob_token), as: :json
    assert_response :created
    assert_equal 1, json['share']['comments_count']
    comment_id = json['comment']['id']

    get "/api/v1/community/shares/#{share_id}", headers: headers
    assert_response :success
    assert_equal ['Love it'], json['share']['comments'].map { |c| c['message'] }

    # The sharer can delete comments on their share; others can't edit someone else's
    patch "/api/v1/community/comments/#{comment_id}", params: { message: 'Edited' }, headers: headers(@alice_token), as: :json
    assert_response :forbidden
    delete "/api/v1/community/comments/#{comment_id}", headers: headers(@alice_token)
    assert_response :success

    get '/api/v1/community/stream', params: { scope: 'world' }, headers: headers
    assert_response :success
    get '/api/v1/community/stream', headers: headers
    assert_response :unauthorized
  end

  test "people can't share someone else's private page, and blocked people drop out of the Stream" do
    post '/api/v1/community/shares', params: { page: "Character-#{@secret.id}" }, headers: headers(@bob_token), as: :json
    assert_response :forbidden

    ContentPageShare.create!(user: @alice, content_page: @hero, message: 'Meet Mira', shared_at: Time.current)
    get '/api/v1/community/stream', params: { scope: 'world' }, headers: headers(@bob_token)
    assert_includes json['shares'].map { |s| s['message'] }, 'Meet Mira'

    UserBlocking.create!(user: @bob, blocked_user: @alice)
    get '/api/v1/community/stream', params: { scope: 'world' }, headers: headers(@bob_token)
    refute(json['shares'].any? { |s| s['user']['id'] == @alice.id })
  end

  test 'only the official app can post, and only sharers edit their shares' do
    other = Doorkeeper::Application.create!(name: 'Other', uid: 'other', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: false)
    post '/api/v1/community/shares', params: { page: "Character-#{@hero.id}" }, headers: headers(token(@alice, application: other)), as: :json
    assert_response :forbidden

    share = ContentPageShare.create!(user: @alice, content_page: @hero, message: 'Hi', shared_at: Time.current)
    patch "/api/v1/community/shares/#{share.id}", params: { message: 'Hacked' }, headers: headers(@bob_token), as: :json
    assert_response :forbidden
    patch "/api/v1/community/shares/#{share.id}", params: { message: 'Hello' }, headers: headers(@alice_token), as: :json
    assert_equal 'Hello', json['share']['message']
  end

  # --- collections ---

  test 'collections: create (Premium), submit, review and pick' do
    post '/api/v1/community/collections', params: { title: 'Heroes' }, headers: headers(@alice_token), as: :json
    assert_response :forbidden

    @alice.update!(selected_billing_plan_id: BillingPlan::PREMIUM_IDS.first)
    post '/api/v1/community/collections',
         params: { title: 'Heroes', privacy: 'public', allow_submissions: true, page_types: %w[Character Dragon] },
         headers: headers(@alice_token), as: :json
    assert_response :created, response.body
    collection_id = json['collection']['id']
    assert_equal ['Character'], json['collection']['page_types']
    assert ContentPageShare.exists?(content_page_type: 'PageCollection', content_page_id: collection_id)

    bobs = Character.create!(user: @bob, name: 'Rook', privacy: 'private')
    post "/api/v1/community/collections/#{collection_id}/submissions", params: { page: "Character-#{bobs.id}", explanation: 'My hero' },
                                                                      headers: headers(@bob_token), as: :json
    assert_response :created, response.body
    refute json['accepted']
    submission_id = json['submission']['id']
    assert_equal 'public', bobs.reload.privacy

    location = Location.create!(user: @bob, name: 'Nope')
    post "/api/v1/community/collections/#{collection_id}/submissions", params: { page: "Location-#{location.id}" }, headers: headers(@bob_token), as: :json
    assert_response :forbidden # not a type this collection takes

    get "/api/v1/community/collections/#{collection_id}/submissions", headers: headers(@bob_token)
    assert_response :forbidden
    get "/api/v1/community/collections/#{collection_id}/submissions", headers: headers(@alice_token)
    assert_equal [submission_id], json['submissions'].map { |s| s['id'] }

    post "/api/v1/community/submissions/#{submission_id}/approve", headers: headers(@alice_token)
    assert_response :success
    assert @bob.notifications.where(reference_code: 'approved-in-collection').exists?

    post "/api/v1/community/collections/#{collection_id}/editor_picks", params: { submission_id: submission_id }, headers: headers(@alice_token), as: :json
    assert_response :success
    assert_equal [1], json['editor_picks'].map { |p| p['editor_pick_position'] }

    get "/api/v1/community/collections/#{collection_id}", headers: headers
    assert_response :success
    assert_equal ['Rook'], json['pages'].map { |p| p['page']['name'] }
    assert_equal ['Rook'], json['editor_picks'].map { |p| p['page']['name'] }
    assert_equal ['bob'], json['contributors'].map { |u| u['username'] }

    post "/api/v1/community/collections/#{collection_id}/follow", headers: headers(@bob_token)
    assert json['collection']['viewer']['following']

    get '/api/v1/community/collections', headers: headers(@bob_token)
    assert_equal [collection_id], json['followed'].map { |c| c['id'] }

    patch "/api/v1/community/collections/#{collection_id}", params: { privacy: 'private' }, headers: headers(@alice_token), as: :json
    assert_response :success
    get "/api/v1/community/collections/#{collection_id}", headers: headers(@bob_token)
    assert_response :not_found

    delete "/api/v1/community/collections/#{collection_id}", headers: headers(@bob_token)
    assert_response :forbidden
    delete "/api/v1/community/collections/#{collection_id}", headers: headers(@alice_token)
    assert_response :success
  end

  test 'pages that went private are hidden from collections' do
    @alice.update!(selected_billing_plan_id: BillingPlan::PREMIUM_IDS.first)
    collection = PageCollection.create!(user: @alice, title: 'Mine', privacy: 'public', page_types: ['Character'])
    PageCollectionSubmission.create!(page_collection: collection, content: @hero, user: @alice, submitted_at: Time.current)
    @hero.update_columns(privacy: 'private')
    @world.update_columns(privacy: 'private')

    get "/api/v1/community/collections/#{collection.id}", headers: headers(@bob_token)
    assert_response :success
    assert_empty json['pages']
  end
end
