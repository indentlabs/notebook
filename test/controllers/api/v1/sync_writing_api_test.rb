require 'test_helper'

# Offline sync of documents, folders, timelines and timeline events for the mobile app
class Api::V1::SyncWritingApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @user.update!(selected_billing_plan_id: BillingPlan::PREMIUM_IDS.first)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    token = Doorkeeper::AccessToken.create!(application: @mobile_client, resource_owner_id: @user.id, scopes: 'read write', expires_in: 1.hour)
    @token    = token.plaintext_token
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    @mira     = Character.create!(user: @user, name: 'Mira', universe: @universe)
  end

  def headers
    { 'Authorization' => "Bearer #{@token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  def pull_all(cursor: 0)
    changes = Hash.new { |h, k| h[k] = [] }
    tombstones = []
    loop do
      get '/api/v1/sync/pull', params: { cursor: cursor }, headers: headers
      assert_response :success
      json['changes'].each { |collection, rows| changes[collection].concat(rows) }
      tombstones.concat(json['tombstones'])
      cursor = json['cursor']
      break unless json['has_more']
    end
    [changes, tombstones, cursor]
  end

  def push(*mutations)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers, as: :json
    assert_response :success
    json['results']
  end

  def mutation(collection, uuid, op: 'upsert', **data)
    { id: SecureRandom.uuid, collection: collection, op: op, uuid: uuid, data: data }
  end

  test 'a pull lists the collections the server syncs' do
    get '/api/v1/sync/pull', params: { cursor: 0 }, headers: headers
    assert_includes json['collections'], 'documents'
    assert_includes json['collections'], 'timeline_events'
  end

  test "pulls the user's documents, folders, timelines and events with tags and linked pages" do
    folder   = Folder.create!(user: @user, title: 'Drafts', context: 'Document')
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>Once</p>', universe: @universe, folder: folder)
    document.update_tags(%w[draft act-one])
    Documents::Analysis::DocumentAnalysisService.create_placeholder_analysis(document)
                                                .document_entities.create!(entity_type: 'Character', entity_id: @mira.id, text: 'Mira')
    timeline = Timeline.create!(user: @user, name: 'History', universe: @universe)
    event    = timeline.timeline_events.first
    event.timeline_event_entities.create!(entity: @mira)
    event.page_tags.create!(tag: 'war', slug: 'war', user: @user)
    Document.create!(user: @other, title: 'Not yours')

    changes, = pull_all

    synced_folder = changes['folders'].detect { |f| f['id'] == folder.id }
    assert_equal 'Drafts', synced_folder['title']

    refute changes['documents'].any? { |d| d['user_id'] == @other.id }
    doc = changes['documents'].detect { |d| d['id'] == document.id }
    assert_equal folder.reload.uuid, doc['folder_uuid']
    assert_equal @universe.reload.uuid, doc['universe_uuid']
    assert_equal %w[draft act-one], doc['tags']
    assert_equal ["Character-#{@mira.id}"], doc['linked_pages']
    assert_equal '<p>Once</p>', doc['body']

    assert_includes changes['timelines'].map { |t| t['uuid'] }, timeline.reload.uuid
    synced_event = changes['timeline_events'].detect { |e| e['id'] == event.id }
    assert_equal timeline.uuid, synced_event['timeline_uuid']
    assert_equal ['war'], synced_event['tags']
    assert_equal ["Character-#{@mira.id}"], synced_event['linked_pages']
  end

  test 'pushes a new document in a new folder, with tags and a link to a page made offline' do
    folder_uuid    = SecureRandom.uuid
    document_uuid  = SecureRandom.uuid
    character_uuid = SecureRandom.uuid

    results = push(
      mutation('pages', character_uuid, type: 'Character', name: 'Tam'),
      mutation('folders', folder_uuid, title: 'Book one'),
      mutation('documents', document_uuid,
               title: 'Prologue', body: '<p>Hi</p>', folder_uuid: folder_uuid,
               universe_uuid: @universe.uuid, status: 'draft', tags: %w[intro], linked_pages: ["Character-#{character_uuid}"])
    )
    assert_equal %w[applied applied applied], results.map { |r| r['status'] }, results.inspect

    document = Document.find_by(uuid: document_uuid)
    assert_equal 'Prologue', document.title
    assert_equal '<p>Hi</p>', document.body
    assert_equal Folder.find_by(uuid: folder_uuid), document.folder
    assert_equal @universe, document.universe
    assert_equal 'draft', document.status
    assert_equal %w[intro], document.page_tags.pluck(:tag)
    tam = Character.find_by(uuid: character_uuid)
    assert_equal ["Character-#{tam.id}"], results.last['record']['linked_pages']

    # Unlinking and retagging
    results = push(mutation('documents', document_uuid, tags: [], linked_pages: []))
    assert_equal 'applied', results.first['status']
    assert_empty document.page_tags.reload
    assert_empty results.first['record']['linked_pages']
  end

  test "documents can't be moved into someone else's universe or edited by others" do
    theirs = Universe.create!(user: @other, name: 'Theirs', privacy: 'public')
    results = push(mutation('documents', SecureRandom.uuid, title: 'X', universe_uuid: theirs.uuid))
    assert_equal 'rejected', results.first['status']
    assert_equal 'forbidden', results.first['code']

    their_document = Document.create!(user: @other, title: 'Theirs', privacy: 'public')
    results = push(mutation('documents', their_document.reload.uuid, title: 'Mine now'))
    assert_equal 'rejected', results.first['status']
    assert_equal 'Theirs', their_document.reload.title
  end

  test 'deleting a document moves it to the trash; deleting a folder moves its documents up' do
    parent   = Folder.create!(user: @user, title: 'Parent')
    folder   = Folder.create!(user: @user, title: 'Child', parent_folder: parent)
    document = Document.create!(user: @user, title: 'Inside', folder: folder)
    _, _, cursor = pull_all

    results = push(mutation('folders', folder.reload.uuid, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert_nil Folder.find_by(id: folder.id)
    assert_equal parent.id, document.reload.folder_id

    changes, tombstones, cursor = pull_all(cursor: cursor)
    assert_equal folder.uuid, tombstones.detect { |t| t['collection'] == 'folders' }['uuid']
    assert_equal parent.reload.uuid, changes['documents'].detect { |d| d['id'] == document.id }['folder_uuid']

    results = push(mutation('documents', document.uuid, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert document.reload.deleted?
  end

  test 'pushes a new timeline without the automatic first event, then its events in order' do
    timeline_uuid = SecureRandom.uuid
    first  = SecureRandom.uuid
    second = SecureRandom.uuid

    results = push(
      mutation('timelines', timeline_uuid, name: 'War', subtitle: 'Years 1-3', universe_uuid: @universe.uuid, tags: %w[history]),
      mutation('timeline_events', first, timeline_uuid: timeline_uuid, title: 'Spark', time_label: 'Year 1', position: 1, event_type: 'inciting_incident'),
      mutation('timeline_events', second, timeline_uuid: timeline_uuid, title: 'Peace', time_label: 'Year 3', position: 2, linked_pages: ["Character-#{@mira.id}"])
    )
    assert_equal %w[applied applied applied], results.map { |r| r['status'] }, results.inspect

    timeline = Timeline.find_by(uuid: timeline_uuid)
    assert_equal %w[Spark Peace], timeline.timeline_events.map(&:title)
    assert_equal 'inciting_incident', timeline.timeline_events.first.event_type
    assert_equal %w[history], timeline.page_tags.pluck(:tag)
    assert_equal [@mira], timeline.timeline_events.last.timeline_event_entities.map(&:entity)

    # Move "Peace" to the top; the sibling gets a new version too
    _, _, cursor = pull_all
    results = push(mutation('timeline_events', second, position: 1))
    assert_equal 'applied', results.first['status']
    assert_equal %w[Peace Spark], timeline.timeline_events.reload.map(&:title)
    changes, = pull_all(cursor: cursor)
    assert_equal({ first => 2, second => 1 }, changes['timeline_events'].to_h { |e| [e['uuid'], e['position']] })

    results = push(mutation('timeline_events', first, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert TimelineEvent.with_deleted.find_by(uuid: first).deleted?
  end

  test 'an invalid event type is rejected' do
    timeline = Timeline.create!(user: @user, name: 'T')
    results = push(mutation('timeline_events', SecureRandom.uuid, timeline_uuid: timeline.reload.uuid, title: 'X', event_type: 'nope'))
    assert_equal 'rejected', results.first['status']
    assert_equal 'invalid', results.first['code']
  end

  test 'creating a timeline needs Premium' do
    @user.update!(selected_billing_plan_id: nil)
    results = push(mutation('timelines', SecureRandom.uuid, name: 'Nope'))
    assert_equal 'rejected', results.first['status']
    assert_equal 'forbidden', results.first['code']
  end

  test 'tag changes on the website reach devices' do
    document = Document.create!(user: @user, title: 'Tagged')
    _, _, cursor = pull_all
    document.update_tags(%w[new-tag])

    changes, = pull_all(cursor: cursor)
    assert_equal %w[new-tag], changes['documents'].detect { |d| d['id'] == document.id }['tags']
  end
end
