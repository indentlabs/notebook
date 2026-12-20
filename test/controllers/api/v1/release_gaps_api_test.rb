require 'test_helper'

# API pieces the mobile app needs for parity with the website: @-links to pages made offline,
# template field options, restoring from the trash, enabled page types and template resets.
class Api::V1::ReleaseGapsApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @user.update!(selected_billing_plan_id: BillingPlan::PREMIUM_IDS.first)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @token    = token_for(@mobile_client)
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    @mira     = Character.create!(user: @user, name: 'Mira', universe: @universe)
  end

  def token_for(application)
    Doorkeeper::AccessToken.create!(application: application, resource_owner_id: @user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  def push(*mutations, token: @token)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers(token), as: :json
    assert_response :success
    json['results']
  end

  def mutation(collection, uuid, op: 'upsert', **data)
    { id: SecureRandom.uuid, collection: collection, op: op, uuid: uuid, data: data }
  end

  def field_for(klass, label)
    PageWriter.new(klass.new(user: @user), user: @user).fields.detect { |f| f.label == label }
  end

  def third_party_token
    app = Doorkeeper::Application.create!(name: 'Some app', uid: 'third-party', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: false)
    token_for(app)
  end

  # --- @-links to pages made offline ---

  test 'uuid @-links in pushed text are stored as page ids' do
    location_uuid = SecureRandom.uuid
    document_uuid = SecureRandom.uuid
    notes = field_for(Character, 'Notes') || PageWriter.new(@mira, user: @user).fields.detect { |f| f.field_type == 'text_area' }
    @mira.reload

    results = push(
      mutation('pages', location_uuid, type: 'Location', name: 'Harbor'),
      mutation('values', SecureRandom.uuid, page_type: 'Character', page_uuid: @mira.uuid, field_uuid: notes.reload.uuid,
                                            value: "Lives at [[Location-#{location_uuid}]]."),
      mutation('documents', document_uuid, title: 'Ch 1', body: "<p>[[Location-#{location_uuid}]] and [[Character-#{@mira.uuid}]]</p>")
    )
    assert_equal %w[applied applied applied], results.map { |r| r['status'] }

    harbor = Location.find_by(uuid: location_uuid)
    assert_equal "Lives at [[Location-#{harbor.id}]].", Attribute.find_by(entity_type: 'Character', entity_id: @mira.id, attribute_field_id: notes.id).value
    assert_equal "<p>[[Location-#{harbor.id}]] and [[Character-#{@mira.id}]]</p>", Document.find_by(uuid: document_uuid).body
  end

  test "uuid @-links to pages the server doesn't have yet are kept, and never read as another page's id" do
    missing = "3#{SecureRandom.uuid[1..]}"
    document_uuid = SecureRandom.uuid
    push(mutation('documents', document_uuid, title: 'Ch 1', body: "<p>[[Character-#{missing}]]</p>"))
    assert_equal "<p>[[Character-#{missing}]]</p>", Document.find_by(uuid: document_uuid).body

    # A uuid starting with a digit used to be read as that id ("3..." => Character 3)
    Character.create!(id: 3, user: @user, name: 'Wrong page') unless Character.exists?(id: 3)
    html = ContentFormatterService.show(text: "[[Character-#{missing}]]", viewing_user: @user)
    refute_includes html, 'Wrong page'

    @mira.reload
    html = ContentFormatterService.show(text: "[[Character-#{@mira.uuid}]]", viewing_user: @user)
    assert_includes html, 'Mira'
  end

  # --- field options ---

  test "field options: input_size and display_style are kept and changed one at a time" do
    category = AttributeCategory.create!(user: @user, entity_type: 'character', label: 'Story', name: 'story')
    link = AttributeField.create!(user: @user, attribute_category: category, label: 'Home', field_type: 'link',
                                  field_options: { 'linkable_types' => ['Location'], 'display_style' => 'cards' })
    text = AttributeField.create!(user: @user, attribute_category: category, label: 'Backstory', field_type: 'text_area')
    link.reload
    text.reload

    results = push(
      mutation('fields', link.uuid, field_options: { linkable_types: %w[Location Town] }),
      mutation('fields', text.uuid, field_options: { input_size: 'large' })
    )
    assert_equal %w[applied applied], results.map { |r| r['status'] }
    assert_equal({ 'linkable_types' => %w[Location Town], 'display_style' => 'cards' }, link.reload.field_options)
    assert_equal({ 'input_size' => 'large' }, text.reload.field_options)
    assert_equal 'large', results.last['record']['field_options']['input_size']

    bad = push(mutation('fields', text.uuid, field_options: { input_size: 'huge' })).first
    assert_equal 'rejected', bad['status']
    assert_equal 'large', text.reload.field_options['input_size']
  end

  # --- restoring from the trash ---

  test 'pushing deleted_at: null restores a page, document, timeline and event from the trash' do
    @mira.reload.destroy
    document = Document.create!(user: @user, title: 'Ch 1')
    document.reload.destroy
    timeline = Timeline.create!(user: @user, name: 'History')
    event    = timeline.timeline_events.first || timeline.timeline_events.create!(title: 'Start')
    event.reload.destroy
    timeline.reload.destroy
    timeline_uuid = Timeline.with_deleted.find(timeline.id).uuid
    event_uuid    = TimelineEvent.with_deleted.find(event.id).uuid
    timeline_uuid ||= begin; Timeline.with_deleted.find(timeline.id).update_columns(uuid: SecureRandom.uuid); Timeline.with_deleted.find(timeline.id).uuid; end
    event_uuid    ||= begin; TimelineEvent.with_deleted.find(event.id).update_columns(uuid: SecureRandom.uuid); TimelineEvent.with_deleted.find(event.id).uuid; end

    results = push(
      mutation('pages', Character.with_deleted.find(@mira.id).uuid, type: 'Character', deleted_at: nil, name: 'Mira again'),
      mutation('documents', Document.with_deleted.find(document.id).uuid, deleted_at: nil),
      mutation('timelines', timeline_uuid, deleted_at: nil),
      mutation('timeline_events', event_uuid, deleted_at: nil)
    )
    assert_equal %w[applied applied applied applied], results.map { |r| r['status'] }, results.inspect
    assert_nil results.first['record']['deleted_at']
    assert_equal 'Mira again', Character.find(@mira.id).name
    assert Document.find(document.id)
    assert Timeline.find(timeline.id)
    assert TimelineEvent.find(event.id)
  end

  test 'a plain edit of a trashed page is still rejected, and third-party apps cannot restore' do
    @mira.reload.destroy
    uuid = Character.with_deleted.find(@mira.id).uuid

    assert_equal 'deleted', push(mutation('pages', uuid, type: 'Character', name: 'Edit')).first['code']
    assert_equal 'forbidden', push(mutation('pages', uuid, type: 'Character', deleted_at: nil), token: third_party_token).first['code']
    assert Character.with_deleted.find(@mira.id).deleted?
  end

  test "only people who may delete a page can restore it, and pages the website deleted for good stay deleted" do
    # The same people who may delete a page may restore it: a contributor can't for the owner's pages
    their_universe = Universe.create!(user: @other, name: 'Theirs', privacy: 'private')
    Contributor.create!(universe: their_universe, user: @user, email: @user.email)
    contributor_page = Character.create!(user: @other, name: 'Theirs', universe: their_universe)
    contributor_page.reload.destroy
    result = push(mutation('pages', Character.with_deleted.find(contributor_page.id).uuid, type: 'Character', deleted_at: nil)).first
    assert_equal 'forbidden', result['code'], result.inspect

    @mira.reload.destroy
    Character.with_deleted.where(id: @mira.id).update_all(deleted_at: '1970-01-01'.to_date)
    result = push(mutation('pages', Character.with_deleted.find(@mira.id).uuid, type: 'Character', deleted_at: nil)).first
    assert_equal 'deleted', result['code']
  end

  # --- enabled page types ---

  test '/me lists enabled page types and PATCH /me sets them' do
    @user.user_content_type_activators.create!(content_type: 'Character')

    get '/api/v1/me', headers: headers
    types = json['content_types'].index_by { |t| t['type'] }
    assert types['Universe']['enabled']
    assert types['Character']['enabled']
    refute types['Creature']['enabled']

    patch '/api/v1/me', params: { enabled_page_types: %w[Location Creature] }, headers: headers, as: :json
    assert_response :success
    assert_equal %w[Creature Location], @user.user_content_type_activators.pluck(:content_type).sort
    assert json['content_types'].detect { |t| t['type'] == 'Creature' }['enabled']

    patch '/api/v1/me', params: { enabled_page_types: %w[Dragon] }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal %w[Creature Location], @user.user_content_type_activators.pluck(:content_type).sort

    patch '/api/v1/me', params: { enabled_page_types: [] }, headers: headers, as: :json
    assert_response :success
    assert_empty @user.user_content_type_activators.reload
  end

  # --- template reset ---

  test 'resets a template to the defaults, and the changes sync' do
    field_for(Character, 'Role') # makes sure the default template exists
    custom = AttributeCategory.create!(user: @user, entity_type: 'character', label: 'Mine', name: 'mine')

    get '/api/v1/templates/Character/reset', headers: headers
    assert_response :success

    post '/api/v1/templates/Character/reset', headers: headers
    assert_response :success, response.body
    assert json['success']
    assert AttributeCategory.with_deleted.find(custom.id).deleted?
    assert @user.attribute_categories.where(entity_type: 'character').exists?

    post '/api/v1/templates/Character/reset', headers: headers(third_party_token)
    assert_response :forbidden

    post '/api/v1/templates/Dragon/reset', headers: headers
    assert_response :not_found
  end
end
