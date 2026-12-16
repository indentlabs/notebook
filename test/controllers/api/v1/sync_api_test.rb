require 'test_helper'

# Offline sync for the mobile app: GET /api/v1/sync/pull and POST /api/v1/sync/push
class Api::V1::SyncApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @token    = app_token(@user)
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    @mira     = Character.create!(user: @user, name: 'Mira', universe: @universe)
    @secret   = Character.create!(user: @other, name: 'Not yours', privacy: 'private')
  end

  def app_token(user, application: @mobile_client, universe_scope: nil)
    token = Doorkeeper::AccessToken.create!(application: application, resource_owner_id: user.id, scopes: 'read write',
                                            expires_in: 1.hour, universe_scope: universe_scope)
    token.plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  # Pulls every page from `cursor`; returns [changes by collection, tombstones, cursor]
  def pull_all(cursor: 0, token: @token, **params)
    changes    = Hash.new { |h, k| h[k] = [] }
    tombstones = []
    loop do
      get '/api/v1/sync/pull', params: { cursor: cursor }.merge(params), headers: headers(token)
      assert_response :success
      json['changes'].each { |collection, rows| changes[collection].concat(rows) }
      tombstones.concat(json['tombstones'])
      cursor = json['cursor']
      break unless json['has_more']
    end
    [changes, tombstones, cursor]
  end

  def push(mutations, token: @token)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers(token), as: :json
    assert_response :success
    json['results']
  end

  def field_for(klass, label, user: @user)
    PageWriter.new(klass.new(user: user), user: user).fields.detect { |f| f.label == label }
  end

  test "a first pull returns the user's pages, templates and values, with uuids" do
    PageWriter.new(@mira, user: @user).write!('Role' => 'Smuggler')

    changes, tombstones, cursor = pull_all

    pages = changes['pages']
    assert_includes pages.map { |p| p['uuid'] }, @universe.reload.uuid
    mira = pages.detect { |p| p['id'] == @mira.id && p['type'] == 'Character' }
    assert_equal @universe.uuid, mira['universe_uuid']
    refute pages.any? { |p| p['id'] == @secret.id && p['type'] == 'Character' }

    role = changes['fields'].detect { |f| f['label'] == 'Role' && changes['categories'].any? { |c| c['uuid'] == f['category_uuid'] && c['entity_type'] == 'Character' } }
    assert role, 'the Character template syncs'
    assert_equal 'role', role['source'], "a default field carries its template key"
    value = changes['values'].detect { |v| v['field_uuid'] == role['uuid'] }
    assert_equal 'Smuggler', value['value']
    assert_equal @mira.reload.uuid, value['page_uuid']

    assert_empty tombstones
    assert cursor.positive?
  end

  test "pulls page through results with has_more" do
    3.times { |i| Character.create!(user: @user, name: "Extra #{i}") }

    get '/api/v1/sync/pull', params: { cursor: 0, limit: 2 }, headers: headers
    assert_response :success
    assert json['has_more']
    assert_equal 2, json['changes'].values.sum(&:size) + json['tombstones'].size
  end

  test "later pulls return only what changed, including soft deletes" do
    _changes, _tombstones, cursor = pull_all
    travel 1.minute

    @mira.update!(name: 'Mira Voss')
    @universe.destroy

    travel 1.minute
    changes, = pull_all(cursor: cursor)

    names = changes['pages'].map { |p| p['name'] }
    assert_includes names, 'Mira Voss'
    universe = changes['pages'].detect { |p| p['type'] == 'Universe' }
    assert universe['deleted_at'].present?
    refute_includes names, 'Not yours'
  end

  test "the cursor doesn't skip past rows changed in the last few seconds" do
    get '/api/v1/sync/pull', params: { cursor: 0 }, headers: headers
    first_cursor = json['cursor']
    get '/api/v1/sync/pull', params: { cursor: first_cursor }, headers: headers

    assert json['changes']['pages'].any? { |p| p['id'] == @mira.id }, 'recent rows come again until they settle'
  end

  test "contributors sync shared universes, and lose them when removed" do
    shared  = Universe.create!(user: @other, name: 'Shared world')
    theirs  = Character.create!(user: @other, name: 'Their hero', universe: shared)
    PageWriter.new(theirs, user: @other).write!('Role' => 'Captain')
    contributor = Contributor.create!(universe: shared, user: @user, email: @user.email)

    changes, _tombstones, cursor = pull_all
    assert changes['pages'].any? { |p| p['id'] == theirs.id && p['type'] == 'Character' }
    assert changes['values'].any? { |v| v['page_uuid'] == theirs.reload.uuid && v['value'] == 'Captain' }
    assert changes['fields'].any? { |f| f['user_id'] == @other.id }, "the owner's template syncs too"

    travel 1.minute
    contributor.destroy
    travel 1.minute
    _changes, tombstones, = pull_all(cursor: cursor)

    tombstone = tombstones.detect { |t| t['uuid'] == shared.reload.uuid }
    assert_equal 'access_lost', tombstone['reason']
    assert_equal 'Universe', tombstone['type']
  end

  test "moving a page out of a shared universe tells contributors to drop it" do
    shared = Universe.create!(user: @other, name: 'Shared world')
    Contributor.create!(universe: shared, user: @user, email: @user.email)
    theirs = Character.create!(user: @other, name: 'Wanderer', universe: shared)
    _changes, _tombstones, cursor = pull_all

    travel 1.minute
    theirs.update!(universe_id: nil)
    travel 1.minute
    _changes, tombstones, = pull_all(cursor: cursor)

    assert_equal [['Character', 'moved']], tombstones.select { |t| t['uuid'] == theirs.reload.uuid }.map { |t| [t['type'], t['reason']] }
  end

  test "a newly shared universe can be pulled on its own from the start" do
    shared = Universe.create!(user: @other, name: 'Shared world')
    theirs = Character.create!(user: @other, name: 'Old page', universe: shared)
    Contributor.create!(universe: shared, user: @user, email: @user.email)

    changes, = pull_all(universe_uuid: shared.reload.uuid)

    assert changes['pages'].any? { |p| p['uuid'] == theirs.reload.uuid }

    get '/api/v1/sync/pull', params: { universe_uuid: Universe.create!(user: @other, name: 'Private').uuid }, headers: headers
    assert_response :not_found
  end

  test "pushing pages and values created offline" do
    page_uuid  = SecureRandom.uuid
    other_uuid = SecureRandom.uuid
    role       = field_for(Character, 'Role')
    results = push([
      { id: 'm1', collection: 'pages', op: 'upsert', uuid: page_uuid, data: { type: 'Character', name: 'Offline Ola', universe_uuid: @universe.reload.uuid, favorite: true } },
      { id: 'm2', collection: 'pages', op: 'upsert', uuid: other_uuid, data: { type: 'Location', name: 'Harbor' } },
      { id: 'm3', collection: 'values', op: 'upsert', uuid: SecureRandom.uuid, data: { page_type: 'Character', page_uuid: page_uuid, field_uuid: role.reload.uuid, value: 'Navigator' } }
    ])

    assert_equal %w[applied applied applied], results.map { |r| r['status'] }, results.inspect
    ola = Character.find_by!(uuid: page_uuid)
    assert_equal 'Offline Ola', ola.name
    assert_equal @universe.id, ola.universe_id
    assert ola.favorite
    assert_equal 'Navigator', Attribute.find_by(entity: ola, attribute_field: role).value
    assert_equal ola.sync_version, results.first['version']
  end

  test "link values can point at pages by uuid" do
    harbor = Location.create!(user: @user, name: 'Harbor')
    link_field = AttributeField.create!(user: @user, attribute_category: field_for(Character, 'Role').attribute_category,
                                        label: 'Home', field_type: 'link', field_options: { 'linkable_types' => ['Location'] })

    results = push([{ id: 'l1', collection: 'values', op: 'upsert', uuid: SecureRandom.uuid,
                      data: { page_type: 'Character', page_uuid: @mira.reload.uuid, field_uuid: link_field.reload.uuid, value: ["Location-#{harbor.reload.uuid}"] } }])

    assert_equal 'applied', results.first['status'], results.inspect
    assert_equal ["Location-#{harbor.id}"], JSON.parse(Attribute.find_by(entity: @mira, attribute_field: link_field).value)
  end

  test "pushes are idempotent by mutation id" do
    uuid = SecureRandom.uuid
    mutation = { id: 'same', collection: 'pages', op: 'upsert', uuid: uuid, data: { type: 'Item', name: 'Lamp' } }

    push([mutation])
    results = push([mutation])

    assert results.first['duplicate']
    assert_equal 1, Item.where(uuid: uuid).count
  end

  test "an edit over a newer change is applied and reported as a conflict" do
    role   = field_for(Character, 'Role')
    writer = PageWriter.new(@mira, user: @user)
    seen   = writer.write_field!(role, 'Pilot')
    writer.write_field!(role, 'Captain') # another device, after this one last synced

    results = push([{ id: 'c1', collection: 'values', op: 'upsert', uuid: seen.uuid, base_version: seen.sync_version,
                      data: { page_type: 'Character', page_uuid: @mira.reload.uuid, field_uuid: role.reload.uuid, value: 'Smuggler' } }])

    assert_equal 'conflict', results.first['status']
    assert_equal 'Captain', results.first['overwritten_value']
    assert_equal 'Smuggler', seen.reload.value
  end

  test "two devices creating the same value get one row" do
    role = field_for(Character, 'Role')
    existing = PageWriter.new(@mira, user: @user).write_field!(role, 'Pilot')
    device_uuid = SecureRandom.uuid

    results = push([{ id: 'v1', collection: 'values', op: 'upsert', uuid: device_uuid,
                      data: { page_type: 'Character', page_uuid: @mira.reload.uuid, field_uuid: role.reload.uuid, value: 'Gunner' } }])

    assert_equal existing.uuid, results.first['uuid']
    assert_equal device_uuid, results.first['client_uuid']
  end

  test "edits to a page deleted elsewhere are rejected: delete wins" do
    @mira.destroy
    role = field_for(Character, 'Role')

    results = push([{ id: 'd1', collection: 'values', op: 'upsert', uuid: SecureRandom.uuid,
                      data: { page_type: 'Character', page_uuid: @mira.uuid, field_uuid: role.reload.uuid, value: 'Ghost' } }])

    assert_equal 'rejected', results.first['status']
    assert_equal 'page_deleted', results.first['code']
    assert results.first['record']['deleted_at'].present?
  end

  test "the app can delete pages, other tokens can't" do
    results = push([{ id: 'del', collection: 'pages', op: 'delete', uuid: @mira.reload.uuid, data: { type: 'Character' } }])
    assert_equal 'applied', results.first['status']
    assert Character.with_deleted.find(@mira.id).deleted?

    item = Item.create!(user: @user, name: 'Keep me')
    pat  = @user.api_keys.create!(name: 'Script', scopes: 'read write').plaintext_token
    results = push([{ id: 'del2', collection: 'pages', op: 'delete', uuid: item.reload.uuid, data: { type: 'Item' } }], token: pat)
    assert_equal 'forbidden', results.first['code']
    refute Item.with_deleted.find(item.id).deleted?
  end

  test "can't touch other people's private pages" do
    results = push([{ id: 'x', collection: 'pages', op: 'upsert', uuid: @secret.reload.uuid, data: { type: 'Character', name: 'Mine now' } }])

    assert_equal 'page_not_found', results.first['code']
    assert_equal 'Not yours', @secret.reload.name
  end

  test "templates: create a category and field, and reorder fields" do
    category_uuid = SecureRandom.uuid
    field_uuid    = SecureRandom.uuid
    results = push([
      { id: 't1', collection: 'categories', op: 'upsert', uuid: category_uuid, data: { entity_type: 'Character', label: 'Secrets', icon: 'lock' } },
      { id: 't2', collection: 'fields', op: 'upsert', uuid: field_uuid, data: { category_uuid: category_uuid, label: 'Hidden past' } },
      { id: 't3', collection: 'fields', op: 'upsert', uuid: SecureRandom.uuid, data: { category_uuid: category_uuid, label: 'Fears' } }
    ])
    assert_equal %w[applied applied applied], results.map { |r| r['status'] }, results.inspect

    past  = AttributeField.find_by!(uuid: field_uuid)
    fears = AttributeField.find_by!(label: 'Fears', user: @user)
    assert_equal 'text_area', past.field_type
    assert_equal [1, 2], [past.position, fears.position]

    before = past.sync_version
    push([{ id: 't4', collection: 'fields', op: 'upsert', uuid: fears.uuid, data: { position: 1 } }])
    assert_equal 2, past.reload.position
    assert past.sync_version > before, 'renumbered siblings get a new version'

    results = push([{ id: 't5', collection: 'fields', op: 'upsert', uuid: SecureRandom.uuid, data: { category_uuid: category_uuid, label: 'Bad', field_type: 'name' } }])
    assert_equal 'rejected', results.first['status']
  end

  test "system fields can't be deleted" do
    name_field = field_for(Character, 'Name')

    results = push([{ id: 'n', collection: 'fields', op: 'delete', uuid: name_field.reload.uuid }])

    assert_equal 'forbidden', results.first['code']
  end

  test "sync needs a connection that reaches every universe" do
    limited = app_token(@user, universe_scope: @universe.id.to_s)

    get '/api/v1/sync/pull', headers: headers(limited)

    assert_response :forbidden
    assert_equal 'insufficient_scope', json['code']
  end

  test "read-only connections can pull but not push" do
    reader = @user.api_keys.create!(name: 'Reader').plaintext_token

    get '/api/v1/sync/pull', headers: headers(reader)
    assert_response :success

    post '/api/v1/sync/push', params: { mutations: [] }, headers: headers(reader), as: :json
    assert_response :forbidden
  end

  test "malformed mutations are rejected one by one" do
    results = push([
      { id: 'bad1', collection: 'spells', op: 'upsert', uuid: SecureRandom.uuid },
      { id: 'bad2', collection: 'pages', op: 'upsert', uuid: 'not-a-uuid', data: { type: 'Character' } },
      { collection: 'pages', op: 'upsert', uuid: SecureRandom.uuid, data: { type: 'Character' } }
    ])

    assert_equal %w[rejected rejected rejected], results.map { |r| r['status'] }
  end

  test "sync bookkeeping stays out of the changelog" do
    attribute = PageWriter.new(@mira, user: @user).write_field!(field_for(Character, 'Role'), 'Pilot')
    attribute.value = 'Captain'
    attribute.send(:assign_sync_columns)

    assert attribute.changes.key?('sync_version')
    assert_equal ['value'], attribute.changelog_changes.keys
  end
end
