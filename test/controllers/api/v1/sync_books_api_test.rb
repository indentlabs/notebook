require 'test_helper'

# Offline sync of books and their chapters for the mobile app (docs/mobile_sync.md, "Books")
class Api::V1::SyncBooksApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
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

  test 'pulls books with tags and their chapters in order' do
    one  = Document.create!(user: @user, title: 'One', body: '<p>a</p>')
    two  = Document.create!(user: @user, title: 'Two', body: '<p>b</p>')
    book = Book.create!(user: @user, name: 'The Long Road', subtitle: 'Part I', blurb: 'A journey', universe: @universe, status: 'revising')
    book.page_tags.create!(tag: 'draft', slug: 'draft', user: @user)
    book.book_documents.create!(document: two)
    book.book_documents.create!(document: one)

    changes, = pull_all
    pulled = changes['books'].find { |b| b['uuid'] == book.reload.uuid }
    assert_equal 'The Long Road', pulled['name']
    assert_equal 'revising', pulled['status']
    assert_equal @universe.reload.uuid, pulled['universe_uuid']
    assert_equal ['draft'], pulled['tags']

    chapters = changes['book_documents'].sort_by { |c| c['position'] }
    assert_equal [two.reload.uuid, one.reload.uuid], chapters.map { |c| c['document_uuid'] }
    assert chapters.all? { |c| c['book_uuid'] == book.uuid }
    assert_includes json['collections'], 'book_documents'
  end

  test "contributors pull books in a shared universe but can't change them" do
    theirs = Universe.create!(user: @other, name: 'Aster', privacy: 'private')
    Contributor.create!(universe: theirs, user: @user, email: @user.email)
    book = Book.create!(user: @other, name: 'Their book', universe: theirs)

    changes, = pull_all
    assert_includes changes['books'].map { |b| b['uuid'] }, book.reload.uuid

    results = push(mutation('books', book.uuid, name: 'Mine now'))
    assert_equal 'forbidden', results.first['code']
  end

  test 'pushes a new book made offline, with chapters, then reorders and removes one' do
    book_uuid = SecureRandom.uuid
    doc_uuid  = SecureRandom.uuid
    old_doc   = Document.create!(user: @user, title: 'Prologue', body: '<p>x</p>')
    first     = SecureRandom.uuid
    second    = SecureRandom.uuid

    results = push(
      mutation('books', book_uuid, name: 'Offline book', status: 'writing', privacy: 'private', universe_uuid: @universe.uuid, tags: %w[novel]),
      mutation('documents', doc_uuid, title: 'Chapter 1', body: '<p>Hi</p>'),
      mutation('book_documents', first, book_uuid: book_uuid, document_uuid: old_doc.uuid, position: 1),
      mutation('book_documents', second, book_uuid: book_uuid, document_uuid: doc_uuid, position: 2)
    )
    assert_equal %w[applied applied applied applied], results.map { |r| r['status'] }, results.inspect

    book = Book.find_by(uuid: book_uuid)
    assert_equal 'Offline book', book.name
    assert_equal @universe.id, book.universe_id
    assert_equal ['novel'], book.page_tags.pluck(:tag)
    assert_equal ['Prologue', 'Chapter 1'], book.book_documents.order(:position).map { |bd| bd.document.title }

    results = push(mutation('book_documents', second, position: 1))
    assert_equal 'applied', results.first['status']
    assert_equal ['Chapter 1', 'Prologue'], book.book_documents.reload.order(:position).map { |bd| bd.document.title }

    _, _, cursor = pull_all
    results = push(mutation('book_documents', first, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert_equal ['Chapter 1'], book.book_documents.reload.map { |bd| bd.document.title }
    assert_equal 'Prologue', old_doc.reload.title, 'the document itself stays'

    _, tombstones, = pull_all(cursor: cursor)
    assert tombstones.any? { |t| t['collection'] == 'book_documents' && t['uuid'] == first }
  end

  test 'a document already in the book is refused with the existing chapter' do
    document = Document.create!(user: @user, title: 'One', body: '<p>a</p>')
    book     = Book.create!(user: @user, name: 'Book')
    existing = book.book_documents.create!(document: document)

    results = push(mutation('book_documents', SecureRandom.uuid, book_uuid: book.uuid, document_uuid: document.uuid))
    assert_equal 'duplicate', results.first['code']
    assert_equal existing.reload.uuid, results.first['record']['uuid']
  end

  test "only your own documents can be chapters" do
    theirs = Document.create!(user: @other, title: 'Not mine', body: '<p>a</p>', privacy: 'public')
    book   = Book.create!(user: @user, name: 'Book')
    results = push(mutation('book_documents', SecureRandom.uuid, book_uuid: book.uuid, document_uuid: theirs.uuid))
    assert_equal 'forbidden', results.first['code']
  end

  test 'an unknown status is refused and a blank name gets a default' do
    results = push(mutation('books', SecureRandom.uuid, name: 'X', status: 'abandoned'))
    assert_equal 'invalid', results.first['code']

    uuid = SecureRandom.uuid
    results = push(mutation('books', uuid, name: ''))
    assert_equal 'applied', results.first['status']
    assert_equal 'Untitled book', Book.find_by(uuid: uuid).name
  end

  test 'deleting a book moves it to the trash' do
    book = Book.create!(user: @user, name: 'Gone soon')
    results = push(mutation('books', book.reload.uuid, op: 'delete'))
    assert_equal 'applied', results.first['status']
    assert Book.with_deleted.find(book.id).deleted?
    assert results.first['record']['deleted_at'].present?
  end

  test 'chapter changes on the website reach devices' do
    document = Document.create!(user: @user, title: 'One', body: '<p>a</p>')
    book     = Book.create!(user: @user, name: 'Book')
    _, _, cursor = pull_all

    row = book.book_documents.create!(document: document)
    changes, _, cursor = pull_all(cursor: cursor)
    assert_equal [row.reload.uuid], changes['book_documents'].map { |c| c['uuid'] }

    row.destroy
    _, tombstones, = pull_all(cursor: cursor)
    assert_equal [row.uuid], tombstones.select { |t| t['collection'] == 'book_documents' }.map { |t| t['uuid'] }
  end

  test 'gallery images on books sync' do
    book = Book.create!(user: @user, name: 'Illustrated')
    assert SyncableImage.owner_class('Book')
    assert_includes SyncImages.sources_for(Book.where(id: book.id)).map(&:klass), ImageUpload
  end
end
