require 'test_helper'

# Page changelogs and document revisions for the mobile app (docs/mobile_sync.md, "History")
class Api::V1::HistoryApiTest < ActionDispatch::IntegrationTest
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

  def push(*mutations)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers, as: :json
    assert_response :success
    json['results']
  end

  def mutation(collection, uuid, op: 'upsert', **data)
    { id: SecureRandom.uuid, collection: collection, op: op, uuid: uuid, data: data }
  end

  def field_for(page, label)
    PageWriter.new(page, user: @user).fields.detect { |f| f.label == label }
  end

  # --- page changelog ---

  test 'values pushed from the app show in the changelog, credited to the person who pushed them' do
    role = field_for(@mira, 'Role')
    push(mutation('values', SecureRandom.uuid, page_type: 'Character', page_uuid: @mira.uuid, field_uuid: role.reload.uuid, value: 'Smuggler'))
    value = Attribute.find_by(entity_type: 'Character', entity_id: @mira.id, attribute_field_id: role.id)
    push(mutation('values', value.uuid, page_type: 'Character', page_uuid: @mira.uuid, field_uuid: role.uuid, value: 'Captain'))

    get "/api/v1/pages/Character/#{@mira.uuid}/changes", headers: headers
    assert_response :success

    changes = json['changes'].select { |c| c['kind'] == 'field' && c['field']['uuid'] == role.uuid }
    assert_equal 2, changes.size
    newest = changes.first
    assert_equal 'Smuggler', newest['field']['old_value']
    assert_equal 'Captain', newest['field']['new_value']
    assert_equal 'Role', newest['field']['label']
    assert_equal @user.id, newest['user']['id']
    assert_equal @mira.uuid, json['page']['uuid']
    assert json['stats']['total_changes'] >= 2
    assert_equal 1, json['stats']['active_days']
    assert json['stats']['weeks'].any?
  end

  test 'the changelog can be fetched by integer id, and only by people who can edit the page' do
    get "/api/v1/pages/Character/#{@mira.id}/changes", headers: headers
    assert_response :success
    assert_equal [], json['changes']

    theirs = Character.create!(user: @other, name: 'Not yours', privacy: 'public')
    get "/api/v1/pages/Character/#{theirs.uuid}/changes", headers: headers
    assert_response :not_found
  end

  test 'private fields are hidden from collaborators, as on the website' do
    shared = Universe.create!(user: @other, name: 'Theirs', privacy: 'private')
    Contributor.create!(universe: shared, user: @user)
    page = Character.create!(user: @other, name: 'Hero', universe: shared)
    secret = AttributeField.create!(user: @other, label: 'Private notes', field_type: 'text_area',
                                    attribute_category: page.class.attribute_categories(@other).first)
    Current.set(user: @other) { PageWriter.new(page, user: @other).save_value!(secret, 'The twist') }

    get "/api/v1/pages/Character/#{page.uuid}/changes", headers: headers
    assert_response :success
    change = json['changes'].detect { |c| c['field'] && c['field']['label'] == 'Private notes' }
    assert change['field']['hidden']
    assert_equal ContentChangeEvent::PRIVATE_PLACEHOLDER, change['field']['new_value']
  end

  test 'gallery activity shows in the changelog' do
    GalleryActivity.new(@mira, user: @user, action: :image_removed, image: ImageUpload.new(id: 9)).send(:create_event)

    get "/api/v1/pages/Character/#{@mira.uuid}/changes", headers: headers
    image = json['changes'].detect { |c| c['kind'] == 'image' }
    assert_equal 'image_removed', image['action']
    assert_equal 'ImageUpload', image['image']['type']
  end

  # --- document revisions ---

  test 'lists revisions newest first without their text, and opens one with its text' do
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>One</p>')
    old = document.document_revisions.create!(title: 'Chapter 1', body: '<p>Zero</p>', created_at: 2.days.ago, updated_at: 2.days.ago)
    old.update_column(:uuid, nil) # from before revisions had uuids
    newer = document.document_revisions.create!(title: 'Chapter 1', body: '<p>Half</p>', created_at: 1.day.ago, updated_at: 1.day.ago)

    get "/api/v1/documents/#{document.uuid}/revisions", headers: headers
    assert_response :success
    assert_equal [newer.uuid, old.reload.uuid], json['revisions'].map { |r| r['uuid'] }
    assert old.uuid.present?
    assert_nil json['revisions'].first['body']
    assert_equal 2, json['total_entries']

    get "/api/v1/documents/#{document.uuid}/revisions/#{old.uuid}", headers: headers
    assert_response :success
    assert_equal '<p>Zero</p>', json['revision']['body']
    assert_equal document.uuid, json['revision']['document_uuid']
  end

  test "revisions stay with people who can edit the document" do
    theirs = Document.create!(user: @other, title: 'Public story', body: '<p>Hi</p>', privacy: 'public')
    get "/api/v1/documents/#{theirs.uuid}/revisions", headers: headers
    assert_response :not_found
  end

  test 'deleting a revision moves it to the trash and tells devices to drop it' do
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>One</p>')
    revision = document.document_revisions.create!(title: 'Chapter 1', body: '<p>Zero</p>')

    delete "/api/v1/documents/#{document.uuid}/revisions/#{revision.uuid}", headers: headers
    assert_response :success
    assert revision.reload.deleted?
    assert SyncTombstone.exists?(user_id: @user.id, collection: 'document_revisions', uuid: revision.uuid)
  end

  test 'a push lists document revisions as a collection, and revisions made offline go up with their times' do
    get '/api/v1/sync/pull', params: { cursor: 0 }, headers: headers
    assert_includes json['collections'], 'document_revisions'

    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>Now</p>')
    uuid = SecureRandom.uuid
    kept = 3.hours.ago.change(usec: 0)
    results = push(mutation('document_revisions', uuid, document_uuid: document.uuid, title: 'Chapter 1',
                            body: '<p>Written on the train</p>', kept_at: kept.iso8601, saved_at: (kept - 1.minute).iso8601))
    assert_equal 'applied', results.first['status']
    assert_nil results.first['record']['body']

    revision = DocumentRevision.find_by(uuid: uuid)
    assert_equal '<p>Written on the train</p>', revision.body
    assert_equal kept, revision.created_at
    assert_equal kept - 1.minute, revision.updated_at
    assert_equal 4, revision.cached_word_count

    # Pushing it again changes nothing
    again = push(mutation('document_revisions', uuid, document_uuid: document.uuid, body: '<p>Changed?</p>'))
    assert_equal 'applied', again.first['status']
    assert_equal '<p>Written on the train</p>', revision.reload.body
  end

  test 'a revision with the same text as the one before it is not kept twice' do
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>Now</p>')
    document.document_revisions.create!(title: 'Chapter 1', body: '<p>Before</p>', created_at: 1.hour.ago, updated_at: 1.hour.ago)

    results = push(mutation('document_revisions', SecureRandom.uuid, document_uuid: document.uuid, title: 'Chapter 1', body: '<p>Before</p>'))
    assert_equal 'applied', results.first['status']
    assert_equal 1, document.document_revisions.count
  end

  test "revisions can't be added to other people's documents" do
    theirs = Document.create!(user: @other, title: 'Theirs', body: '<p>Hi</p>', privacy: 'public')
    results = push(mutation('document_revisions', SecureRandom.uuid, document_uuid: theirs.uuid, body: '<p>Mine now</p>'))
    assert_equal 'rejected', results.first['status']
    assert_equal 0, theirs.document_revisions.count
  end

  test 'deleting a revision through push' do
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>One</p>')
    revision = document.document_revisions.create!(title: 'Chapter 1', body: '<p>Zero</p>')
    results = push(mutation('document_revisions', revision.uuid, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert revision.reload.deleted?
  end

  test 'restoring a revision on the app keeps the text it replaces and does not count restored words as written' do
    document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>one two three four five six</p>')
    revision = document.document_revisions.create!(title: 'Chapter 1', body: '<p>one</p>', created_at: 1.hour.ago, updated_at: 1.hour.ago)

    push(mutation('documents', document.uuid, title: 'Chapter 1', body: '<p>one</p>', restored_from_revision: revision.uuid))

    document.reload
    assert_equal '<p>one</p>', document.body
    assert_equal 1, document.cached_word_count
    newest = document.document_revisions.order(created_at: :desc, id: :desc).first
    assert_equal '<p>one two three four five six</p>', newest.body
  end
end
