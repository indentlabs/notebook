require 'test_helper'

# Gallery images for the mobile app: POST /api/v1/images uploads a file, and the `images`
# collection syncs each image's details through pull and push (docs/mobile_sync.md).
class Api::V1::SyncImagesApiTest < ActionDispatch::IntegrationTest
  # Crops that fit gallery_test.png (64x40)
  SQUARE = { 'x' => 0, 'y' => 0, 'w' => 0.625, 'h' => 1 }.freeze
  BANNER = { 'x' => 0, 'y' => 0, 'w' => 1, 'h' => 0.5333 }.freeze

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
  end

  def app_token(user, application: @mobile_client)
    Doorkeeper::AccessToken.create!(application: application, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  def upload(owner: @mira, uuid: SecureRandom.uuid, token: @token, file: fixture_file_upload('gallery_test.png', 'image/png'), **params)
    post '/api/v1/images', params: { uuid: uuid, owner_type: owner.class.name, owner_uuid: owner.uuid, file: file }.merge(params), headers: headers(token)
    json
  end

  def pull_images(cursor: 0, token: @token)
    rows = []
    tombstones = []
    loop do
      get '/api/v1/sync/pull', params: { cursor: cursor }, headers: headers(token)
      assert_response :success
      rows.concat(json['changes']['images'])
      tombstones.concat(json['tombstones'])
      cursor = json['cursor']
      break unless json['has_more']
    end
    [rows, tombstones, cursor]
  end

  def push(mutations, token: @token)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers(token), as: :json
    assert_response :success
    json['results']
  end

  def stored_image(path, owner: @mira, **attrs)
    File.open(Rails.root.join('test/fixtures/files', path)) do |file|
      ImageUpload.create!({ user: @user, content: owner, src: file, privacy: 'public' }.merge(attrs))
    end
  end

  test 'uploading a file creates the image with the device uuid and charges upload space' do
    uuid = SecureRandom.uuid
    before_kb = @user.reload.upload_bandwidth_kb

    body = upload(uuid: uuid, privacy: 'private')
    assert_response :created

    image = ImageUpload.find_by(uuid: uuid)
    assert image, 'stored with the uuid the device made'
    assert_equal @mira, image.content
    assert_equal 'private', image.privacy
    assert_equal uuid, body['image']['uuid']
    assert_equal 'upload', body['image']['kind']
    assert_equal 'Character', body['image']['owner_type']
    assert_equal @mira.uuid, body['image']['owner_uuid']
    assert body['image']['urls']['xlarge'].start_with?('http://www.example.com/'), 'paths become full URLs'
    assert_operator body['image']['width'], :>, 0
    assert_equal before_kb - image.bandwidth_kb, body['remaining_kb']
    assert_equal before_kb - image.bandwidth_kb, @user.reload.upload_bandwidth_kb
  end

  test 'repeating an upload returns the stored image without charging again' do
    uuid = SecureRandom.uuid
    upload(uuid: uuid)
    assert_response :created
    charged = @user.reload.upload_bandwidth_kb

    assert_no_difference -> { ImageUpload.count } do
      body = upload(uuid: uuid)
      assert_response :ok
      assert_equal uuid, body['image']['uuid']
    end
    assert_equal charged, @user.reload.upload_bandwidth_kb
  end

  test 'uploads are refused with a code the app can show' do
    @user.update_column(:upload_bandwidth_kb, 0)
    body = upload
    assert_response :unprocessable_entity
    assert_equal 'out_of_bandwidth', body['code']

    @user.update_column(:upload_bandwidth_kb, 50_000)
    body = upload(file: fixture_file_upload('not_an_image.txt', 'text/plain'))
    assert_response :unprocessable_entity
    assert_equal 'not_an_image', body['code']

    secret = Character.create!(user: @other, name: 'Not yours', privacy: 'private')
    upload(owner: secret)
    assert_response :not_found

    shared = Character.create!(user: @other, name: 'Public, not yours', privacy: 'public')
    body = upload(owner: shared)
    assert_response :forbidden
    assert_equal 'forbidden', body['code']
  end

  test 'images sync in the pull with their framing and covers, on pages documents and timelines' do
    image = stored_image('gallery_test.png', pinned: true, notes: 'At the docks', cover_for: ['banner'],
                         focal_x: 0.25, crops: { 'square' => SQUARE })
    document = Document.create!(user: @user, title: 'Chapter 1')
    on_document = stored_image('gallery_test.jpg', owner: document)
    stored_image('gallery_test.jpg', owner: Character.create!(user: @other, name: 'Not yours', privacy: 'private'))

    rows, = pull_images
    rows.select! { |row| [@mira.uuid, document.uuid].include?(row['owner_uuid']) }
    assert_equal [image.reload.uuid, on_document.reload.uuid].sort, rows.map { |row| row['uuid'] }.sort
    assert_not pull_images.first.any? { |r| r['user_id'] == @other.id }, "another user's private page's images stay out"

    row = rows.detect { |r| r['uuid'] == image.uuid }
    assert_equal 'Character', row['owner_type']
    assert_equal @mira.uuid, row['owner_uuid']
    assert_equal true, row['pinned']
    assert_equal ['banner'], row['cover_for']
    assert_equal 'At the docks', row['notes']
    assert_in_delta 0.25, row['focal_x']
    assert_equal SQUARE.transform_values(&:to_f), row['crops']['square']
    assert row['urls'].key?('banner')
    assert_equal document.uuid, rows.detect { |r| r['uuid'] == on_document.uuid }['owner_uuid']
  end

  test 'push changes notes, privacy and framing, merging crops per shape' do
    image = stored_image('gallery_test.png', crops: { 'banner' => BANNER })
    image.update!(uuid: SecureRandom.uuid) if image.uuid.blank?

    results = push([{ id: 'm-1', collection: 'images', op: 'upsert', uuid: image.uuid,
                      data: { notes: 'Mira at dawn', privacy: 'private', focal_x: 0.3, focal_y: 0.4,
                              crops: { square: SQUARE } } }])
    assert_equal 'applied', results.first['status'], results.first['message']

    image.reload
    assert_equal 'Mira at dawn', image.notes
    assert_equal 'private', image.privacy
    assert_in_delta 0.3, image.focal_x
    assert_equal %w[banner square], image.crops.keys.sort, 'the banner crop made elsewhere survives'

    results = push([{ id: 'm-2', collection: 'images', op: 'upsert', uuid: image.uuid, data: { crops: { banner: nil } } }])
    assert_equal 'applied', results.first['status']
    assert_equal %w[square], image.reload.crops.keys
  end

  test 'covers and order work like the website, and other images get new versions' do
    first  = stored_image('gallery_test.png', pinned: true, cover_for: ['banner'])
    second = stored_image('gallery_test.jpg')
    third  = stored_image('gallery_test.png')
    _, _, cursor = pull_images

    results = push([
      { id: 'c-1', collection: 'images', op: 'upsert', uuid: second.reload.uuid, data: { pinned: true, cover_for: ['banner'] } },
      { id: 'c-2', collection: 'images', op: 'upsert', uuid: third.reload.uuid, data: { position: 1 } }
    ])
    assert_equal %w[applied applied], results.map { |r| r['status'] }

    assert_not first.reload.pinned
    assert_equal [], first.cover_for
    assert second.reload.pinned
    assert_equal ['banner'], second.cover_for
    assert_equal [third.id, first.id, second.id], ImageUpload.where(content: @mira).order(:position).pluck(:id)

    rows, = pull_images(cursor: cursor)
    rows.select! { |row| row['owner_uuid'] == @mira.uuid }
    assert_equal [first.uuid, second.uuid, third.uuid].sort, rows.map { |r| r['uuid'] }.uniq.sort, 'every image whose cover or position changed syncs again'
  end

  test 'the website changing a cover sends the images to devices' do
    first  = stored_image('gallery_test.png', pinned: true)
    second = stored_image('gallery_test.jpg')
    _, _, cursor = pull_images

    ContentCoverService.toggle!(second)

    rows, = pull_images(cursor: cursor)
    rows.select! { |row| row['owner_uuid'] == @mira.uuid }
    assert_equal [first.reload.uuid, second.reload.uuid].sort, rows.map { |r| r['uuid'] }.uniq.sort
    assert_equal true, rows.reverse.detect { |r| r['uuid'] == second.uuid }['pinned']
  end

  test 'deleting an image gives back its upload space and tombstones it; other apps cannot delete' do
    image = stored_image('gallery_test.png')
    image.update!(notes: 'x')
    uuid = image.reload.uuid
    _, _, cursor = pull_images

    third_party = Doorkeeper::Application.create!(name: 'Other app', uid: 'other-app', redirect_uri: 'https://example.com/cb', scopes: 'read write')
    results = push([{ id: 'd-0', collection: 'images', op: 'delete', uuid: uuid }], token: app_token(@user, application: third_party))
    assert_equal 'rejected', results.first['status']
    assert ImageUpload.exists?(image.id)

    space = @user.reload.upload_bandwidth_kb
    results = push([{ id: 'd-1', collection: 'images', op: 'delete', uuid: uuid }])
    assert_equal 'applied', results.first['status']
    assert_not ImageUpload.exists?(image.id)
    assert_equal space + image.bandwidth_kb, @user.reload.upload_bandwidth_kb

    _, tombstones, = pull_images(cursor: cursor)
    assert tombstones.any? { |t| t['collection'] == 'images' && t['uuid'] == uuid && t['reason'] == 'deleted' }
  end

  test "push can't touch images on pages the user can't edit" do
    shared = Character.create!(user: @other, name: 'Public, not yours', privacy: 'public')
    image = File.open(Rails.root.join('test/fixtures/files/gallery_test.png')) do |file|
      ImageUpload.create!(user: @other, content: shared, src: file, privacy: 'public')
    end

    results = push([{ id: 'f-1', collection: 'images', op: 'upsert', uuid: image.reload.uuid, data: { notes: 'mine now' } }])
    assert_equal 'rejected', results.first['status']
    assert_nil image.reload.notes

    results = push([{ id: 'f-2', collection: 'images', op: 'upsert', uuid: SecureRandom.uuid, data: { notes: 'hi' } }])
    assert_equal 'image_not_found', results.first['code']
  end

  test 'saved Basil images sync too, and deleting one moves it to the trash' do
    basil = BasilCommission.create!(user: @user, entity: @mira, prompt: 'Mira', style: 'painting', saved_at: Time.current, completed_at: Time.current)
    BasilCommission.create!(user: @user, entity: @mira, prompt: 'not saved', style: 'painting', completed_at: Time.current)

    rows, = pull_images
    rows.select! { |row| row['owner_uuid'] == @mira.uuid }
    assert_equal [basil.reload.uuid], rows.map { |r| r['uuid'] }, 'only images saved to the gallery'
    assert_equal 'basil', rows.first['kind']

    results = push([{ id: 'b-1', collection: 'images', op: 'delete', uuid: basil.uuid }])
    assert_equal 'applied', results.first['status']
    assert results.first['record']['deleted_at'].present?
    assert BasilCommission.with_deleted.find(basil.id).deleted?
  end

  test 'me reports upload space' do
    stored_image('gallery_test.png')
    get '/api/v1/me', headers: headers
    assert_response :success
    space = json['upload_space']
    assert_equal @user.reload.upload_bandwidth_kb, space['remaining_kb']
    assert_operator space['used_kb'], :>, 0
    assert_equal space['remaining_kb'] + space['used_kb'], space['total_kb']
  end
end
