require 'test_helper'

# The forum API for the mobile app (docs/forum_api.md)
class Api::V1::ForumApiTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @user.update_columns(username: 'quill', forum_guidelines_accepted_at: 1.day.ago, created_at: 1.year.ago)
    @other.update_columns(username: 'inkwell', forum_guidelines_accepted_at: 1.day.ago, created_at: 1.year.ago)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @board = Thredded::Messageboard.create!(name: 'Worldbuilding help', description: 'Ask anything')
    @topic, @first_post = start_topic(@other, 'How do I name a river?', 'Looking for ideas for a **big** river.')
  end

  def start_topic(user, title, content, board: @board)
    form = Thredded::TopicForm.new(title: title, content: content, user: user, messageboard: board)
    assert form.save, form.errors.full_messages.to_sentence
    [form.topic.reload, form.post.reload]
  end

  def reply(user, topic, content)
    form = Thredded::PostForm.new(user: user, topic: topic, post_params: { content: content })
    assert form.save
    form.post.reload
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

  test 'anyone can read boards, topics and posts without signing in' do
    get '/api/v1/forum/boards', headers: { 'Accept' => 'application/json' }
    assert_response :success
    board = json['groups'].flat_map { |g| g['boards'] }.find { |b| b['id'] == @board.id }
    assert_equal 'Worldbuilding help', board['name']
    assert_equal 1, board['topics_count']
    assert_equal 'How do I name a river?', board['last_topic']['title']

    get "/api/v1/forum/boards/#{@board.slug}/topics"
    assert_response :success
    assert_equal [@topic.id], json['topics'].map { |t| t['id'] }
    assert_equal false, json['can_post']
    assert_equal false, json['topics'].first['can']['reply']

    get "/api/v1/forum/topics/#{@topic.slug}"
    assert_response :success
    post = json['posts'].first
    assert_equal @first_post.id, post['id']
    assert_includes post['body_html'], '<strong>big</strong>'
    assert_equal 'inkwell', post['author']['username']
    assert post['first_post']
    assert_equal false, post['can']['report']
  end

  test 'signed-out readers cannot see their unread topics or post' do
    get '/api/v1/forum/topics/unread'
    assert_response :unauthorized

    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Hi' }, as: :json
    assert_response :unauthorized
  end

  test 'opening a topic marks it read and the first unread page follows' do
    get '/api/v1/forum/me', headers: headers
    assert_equal 0, json['unread']['topics']

    Thredded::UserTopicFollow.create_unless_exists(@user.id, @topic.id)
    get '/api/v1/forum/me', headers: headers
    assert_equal 1, json['unread']['topics'], 'a followed topic I never opened is unread'

    get "/api/v1/forum/topics/#{@topic.id}?page=first_unread", headers: headers
    assert_response :success
    assert_equal 1, json['pagination']['page']
    assert json['topic']['followed']

    get '/api/v1/forum/me', headers: headers
    assert_equal 0, json['unread']['topics']

    reply(@other, @topic, 'Bump')
    get "/api/v1/forum/boards/#{@board.id}/topics", headers: headers
    assert json['topics'].first['unread']
    assert_equal 1, json['topics'].first['unread_posts_count']
  end

  test 'starting a topic and replying, from the app' do
    post "/api/v1/forum/boards/#{@board.slug}/topics", params: { title: 'Maps', content: 'How big should a continent be?' }, headers: headers, as: :json
    assert_response :created
    assert_equal 'Maps', json['topic']['title']
    assert_equal false, json['held_for_moderation']
    topic = Thredded::Topic.find(json['topic']['id'])
    assert_equal 'mobile', topic.first_post.source
    assert topic.followers.include?(@user), 'starting a topic follows it'

    post "/api/v1/forum/topics/#{@topic.slug}/posts", params: { content: 'Name it after a myth.', quote_post_id: @first_post.id }, headers: headers, as: :json
    assert_response :created
    assert json['post']['content'].start_with?('> Looking for ideas')
    assert json['post']['can']['edit']
    assert json['post']['can']['delete']

    patch "/api/v1/forum/posts/#{json['post']['id']}", params: { content: 'Name it after a legend.' }, headers: headers, as: :json
    assert_response :success
    assert_includes json['post']['body_html'], 'legend'

    delete "/api/v1/forum/posts/#{json['post']['id']}", headers: headers
    assert_response :success
  end

  test 'posting needs a confirmed email and the community guidelines' do
    @user.update_columns(forum_guidelines_accepted_at: nil)
    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Hello' }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal 'guidelines_required', json['code']

    get '/api/v1/forum/guidelines', headers: headers
    assert_response :success
    assert json['guidelines']['rules'].any?
    assert_equal false, json['accepted']

    post '/api/v1/forum/guidelines/accept', headers: headers
    assert_response :success
    assert @user.reload.forum_guidelines_accepted_at.present?

    @user.update_columns(confirmed_at: nil)
    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Hello' }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal 'confirm_email_required', json['code']
  end

  test 'locked topics take no replies' do
    @topic.update!(locked: true)
    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Hello' }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal 'topic_locked', json['code']
  end

  test 'filtered words hold a post for moderation, on the app and the website' do
    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Best online casino deals here' }, headers: headers, as: :json
    assert_response :created
    assert json['held_for_moderation']
    assert Thredded::Post.find(json['post']['id']).pending_moderation?

    _topic, held = start_topic(@user, 'Free VIAGRA', 'Nothing to see')
    assert held.pending_moderation?, 'a filtered title holds the new topic'

    _topic, fine = start_topic(@user, 'Classic assassins', 'Stories about the class of assassins')
    assert fine.approved?, 'words inside other words are not matched'
  end

  test 'third-party apps can read the forums but not post' do
    agent = Doorkeeper::Application.create!(name: 'Some agent', uid: 'agent', redirect_uri: 'https://example.com/cb', scopes: 'read write')
    get "/api/v1/forum/topics/#{@topic.id}", headers: headers(@user, application: agent)
    assert_response :success

    post "/api/v1/forum/topics/#{@topic.id}/posts", params: { content: 'Hi' }, headers: headers(@user, application: agent), as: :json
    assert_response :forbidden
    assert_equal 'first_party_only', json['code']
  end

  test 'reporting a post sends it to the moderators with the reason' do
    reported = reply(@other, @topic, 'Something rude')
    assert_enqueued_with(job: NotifyDiscordOfForumReportJob) do
      post "/api/v1/forum/posts/#{reported.id}/report", params: { reason: 'Rude to me' }, headers: headers, as: :json
    end
    assert_response :success
    assert reported.reload.pending_moderation?
    assert_equal 'Rude to me', ForumReport.last.reason
    assert_equal @user, ForumReport.last.user
  end

  test 'blocking someone hides their posts' do
    reply(@other, @topic, 'A reply from someone I will block')
    post "/api/v1/forum/users/#{@other.id}/block", headers: headers
    assert_response :success

    get "/api/v1/forum/topics/#{@topic.id}", headers: headers
    assert_empty json['posts']

    get '/api/v1/forum/blocked', headers: headers
    assert_equal [@other.id], json['users'].map { |u| u['id'] }

    delete "/api/v1/forum/users/#{@other.id}/block", headers: headers
    get "/api/v1/forum/topics/#{@topic.id}", headers: headers
    assert_equal 2, json['posts'].size
  end

  test 'private messages: start, reply, read and blocking' do
    post '/api/v1/forum/conversations', params: { title: 'Collab?', content: 'Want to build a world together?', user_ids: [@other.id] }, headers: headers, as: :json
    assert_response :created
    conversation_id = json['conversation']['id']
    assert_equal [@user.id, @other.id].sort, json['conversation']['people'].map { |p| p['id'] }.sort

    get '/api/v1/forum/me', headers: headers(@other)
    assert_equal 1, json['unread']['messages']

    get "/api/v1/forum/conversations/#{conversation_id}", headers: headers(@other)
    assert_response :success
    assert_equal 'Want to build a world together?', json['messages'].first['content']

    post "/api/v1/forum/conversations/#{conversation_id}/posts", params: { content: 'Yes!' }, headers: headers(@other), as: :json
    assert_response :created

    get '/api/v1/forum/conversations', headers: headers
    assert json['conversations'].first['unread']

    get "/api/v1/forum/conversations/#{conversation_id}", headers: headers(@user, application: @mobile_client)
    assert_equal %w[Want\ to\ build\ a\ world\ together? Yes!], json['messages'].map { |m| m['content'] }

    UserBlocking.create!(user_id: @other.id, blocked_user_id: @user.id)
    post "/api/v1/forum/conversations/#{conversation_id}/posts", params: { content: 'Hello?' }, headers: headers, as: :json
    assert_response :forbidden

    post '/api/v1/forum/conversations', params: { title: 'Again', content: 'Hi', user_ids: [@other.id] }, headers: headers, as: :json
    assert_response :unprocessable_entity

    get "/api/v1/forum/conversations/#{conversation_id}", headers: headers(@other)
    assert_equal ['Yes!'], json['messages'].map { |m| m['content'] }, "messages from people you blocked are hidden"
  end

  test 'others cannot read a conversation they are not in' do
    form = Thredded::PrivateTopicForm.new(title: 'Secret', content: 'Shh', user_ids: [@user.id.to_s], user: @other)
    assert form.save
    third = User.create!(email: 'three@example.com', password: 'password123', confirmed_at: Time.current)
    get "/api/v1/forum/conversations/#{form.private_topic.id}", headers: headers(third)
    assert_response :not_found
  end

  test 'search, followed topics, preview and post links' do
    get '/api/v1/forum/search', params: { q: 'river' }, headers: headers
    assert_response :success
    assert_equal [@topic.id], json['topics'].map { |t| t['id'] }

    post "/api/v1/forum/topics/#{@topic.id}/follow", headers: headers
    get '/api/v1/forum/topics/followed', headers: headers
    assert_equal [@topic.id], json['topics'].map { |t| t['id'] }
    delete "/api/v1/forum/topics/#{@topic.id}/follow", headers: headers
    get '/api/v1/forum/topics/followed', headers: headers
    assert_empty json['topics']

    post '/api/v1/forum/preview', params: { content: '*hello*' }, headers: headers, as: :json
    assert_includes json['html'], '<em>hello</em>'

    get "/api/v1/forum/posts/#{@first_post.id}"
    assert_equal @topic.id, json['topic']['id']
    assert_equal 1, json['page']
  end

  test 'saving a topic as a document' do
    post "/api/v1/forum/topics/#{@topic.id}/save_to_document", headers: headers
    assert_response :created
    assert Document.where(user_id: @user.id, id: json['document']['id']).exists?
  end

  test 'settings and push devices' do
    get '/api/v1/forum/me', headers: headers
    assert json['settings']['push_replies']

    patch '/api/v1/forum/settings', params: { push_replies: false, follow_on_mention: false }, headers: headers, as: :json
    assert_response :success
    assert_equal false, json['settings']['push_replies']
    assert_equal false, json['settings']['follow_on_mention']
    assert json['settings']['push_messages']

    post '/api/v1/forum/devices', params: { token: 'ExponentPushToken[abc123]', platform: 'android' }, headers: headers, as: :json
    assert_response :created
    assert_equal @user, PushDevice.find_by(token: 'ExponentPushToken[abc123]').user

    post '/api/v1/forum/devices', params: { token: 'not a token' }, headers: headers, as: :json
    assert_response :unprocessable_entity

    delete '/api/v1/forum/devices', params: { token: 'ExponentPushToken[abc123]' }, headers: headers, as: :json
    assert_not PushDevice.exists?(token: 'ExponentPushToken[abc123]')
  end

  test 'replies in followed topics and new messages send push notifications' do
    PushDevice.register!(user: @other, token: 'ExponentPushToken[other]', platform: 'ios')
    sent = []
    ForumPushJob.class_eval do
      alias_method :original_deliver, :deliver
      define_method(:deliver) { |messages| sent.concat(messages) }
    end

    perform_enqueued_jobs do
      reply(@user, @topic, 'Try @inkwell, call it the Silverrun.')
    end
    assert_equal 1, sent.size
    assert_equal 'ExponentPushToken[other]', sent.first[:to]
    assert_includes sent.first[:title], 'mentioned you'
    assert_equal 'reply', sent.first[:data][:type]

    sent.clear
    perform_enqueued_jobs do
      form = Thredded::PrivateTopicForm.new(title: 'Hi', content: 'A message', user_ids: [@other.id.to_s], user: @user)
      assert form.save
    end
    assert_equal 1, sent.size
    assert_equal 'message', sent.first[:data][:type]
  ensure
    ForumPushJob.class_eval do
      if method_defined?(:original_deliver)
        alias_method :deliver, :original_deliver
        remove_method :original_deliver
      end
    end
  end
end
