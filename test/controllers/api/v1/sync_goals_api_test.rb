require 'test_helper'

# Writing goals and the words-written ledger in mobile sync (docs/mobile_sync.md,
# "Writing goals and words written")
class Api::V1::SyncGoalsApiTest < ActionDispatch::IntegrationTest
  ZONE = 'Mountain Time (US & Canada)'.freeze

  setup do
    Rack::Attack.reset!
    @user  = users(:one)
    @other = users(:two)
    @user.update!(time_zone: ZONE, time_zone_chosen_at: Time.current)
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @token    = token_for(@user)
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    @mira     = Character.create!(user: @user, name: 'Mira', universe: @universe)
  end

  def token_for(user, application: @mobile_client)
    Doorkeeper::AccessToken.create!(application: application, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  def pull_all(token: @token)
    changes = Hash.new { |h, k| h[k] = [] }
    tombstones = []
    cursor = 0
    loop do
      get '/api/v1/sync/pull', params: { cursor: cursor }, headers: headers(token)
      assert_response :success
      json['changes'].each { |collection, rows| changes[collection].concat(rows) }
      tombstones.concat(json['tombstones'])
      cursor = json['cursor']
      break unless json['has_more']
    end
    [changes, tombstones]
  end

  def push(*mutations, token: @token)
    post '/api/v1/sync/push', params: { mutations: mutations }, headers: headers(token), as: :json
    assert_response :success
    json['results']
  end

  def mutation(collection, uuid, op: 'upsert', edited_at: nil, count_words: nil, **data)
    { id: SecureRandom.uuid, collection: collection, op: op, uuid: uuid, data: data,
      edited_at: edited_at&.iso8601, count_words: count_words }.compact
  end

  def role_field(user: @user)
    PageWriter.new(Character.new(user: user), user: user).fields.detect { |f| f.label == 'Role' }
  end

  def value_mutation(page, text, user: @user, **options)
    field = role_field(user: page.user)
    mutation('values', SecureRandom.uuid, page_type: 'Character', page_uuid: page.reload.uuid,
             field_uuid: field.reload.uuid, value: text, **options)
  end

  def credited(entity, user: @user)
    WordCountUpdate.where(entity: entity, user_id: user.id).order(:for_date).map { |row| [row.for_date, row.counted_words] }
  end

  test 'writing goals sync both ways, and deleting one leaves a tombstone' do
    goal = @user.writing_goals.create!(title: 'NaNoWriMo', target_word_count: 50_000, start_date: Date.new(2026, 11, 1), end_date: Date.new(2026, 11, 30))
    @other.writing_goals.create!(title: 'Not yours', target_word_count: 100, start_date: Date.current, end_date: Date.current + 7)

    changes, = pull_all
    assert_equal [goal.reload.uuid], changes['writing_goals'].map { |g| g['uuid'] }
    pulled = changes['writing_goals'].first
    assert_equal '2026-11-01', pulled['start_date']
    assert_equal 50_000, pulled['target_word_count']
    assert_equal true, pulled['active']
    assert_includes json['collections'], 'writing_goals'

    uuid = SecureRandom.uuid
    result, = push(mutation('writing_goals', uuid, title: 'Week Sprint', target_word_count: 10_000,
                            start_date: '2026-12-20', end_date: '2026-12-27', active: true, archived: false))
    assert_equal 'applied', result['status'], result.inspect
    made = WritingGoal.find_by(uuid: uuid)
    assert_equal @user.id, made.user_id
    assert_equal Date.new(2026, 12, 27), made.end_date

    result, = push(mutation('writing_goals', uuid, completed_at: '2026-12-21T10:00:00Z', active: false))
    assert_equal 'applied', result['status']
    refute made.reload.active
    assert made.completed_at

    result, = push(mutation('writing_goals', uuid, end_date: '2026-12-19'))
    assert_equal 'rejected', result['status']
    assert_equal 'invalid', result['code']

    push(mutation('writing_goals', uuid, op: 'delete'))
    assert_nil WritingGoal.find_by(uuid: uuid)
    _, tombstones = pull_all
    assert tombstones.any? { |t| t['collection'] == 'writing_goals' && t['uuid'] == uuid }
  end

  test "someone else's goal can't be changed or deleted" do
    theirs = @other.writing_goals.create!(title: 'Theirs', target_word_count: 100, start_date: Date.current, end_date: Date.current + 7)
    theirs.reload
    result, = push(mutation('writing_goals', theirs.uuid, title: 'Mine'))
    assert_equal 'rejected', result['status']
    result, = push(mutation('writing_goals', theirs.uuid, op: 'delete'))
    assert_equal 'rejected', result['status']
    assert_equal 'Theirs', theirs.reload.title
  end

  test 'writing done offline counts on the day it was written, in the account time zone' do
    travel_to Time.utc(2026, 12, 20, 18, 0) do
      @token = token_for(@user)
      # 11 PM on the 17th in Denver is already the 18th in UTC
      written_at = Time.utc(2026, 12, 18, 6, 0)
      result, = push(value_mutation(@mira, 'A smuggler with a heart of gold', edited_at: written_at))
      assert_equal 'applied', result['status'], result.inspect

      assert_equal [[Date.new(2026, 12, 17), 7]], credited(@mira)

      changes, = pull_all
      row = changes['word_counts'].detect { |r| r['entity_uuid'] == @mira.reload.uuid }
      assert row, 'the pull right after the push has the row'
      assert_equal 'Character', row['entity_type']
      assert_equal '2026-12-17', row['for_date']
      assert_equal 7, row['word_count'] - row['starting_count']
      assert_includes json['collections'], 'word_counts'
    end
  end

  test 'a time in the future counts as now' do
    travel_to Time.utc(2026, 12, 20, 18, 0) do
      @token = token_for(@user)
      push(value_mutation(@mira, 'one two three', edited_at: 3.days.from_now))
      assert_equal [[Date.new(2026, 12, 20), 3]], credited(@mira)
    end
  end

  test 'documents, timeline events and books count dated writing too' do
    travel_to Time.utc(2026, 12, 20, 18, 0) do
      @token = token_for(@user)
      day_before = 1.day.ago
      doc_uuid = SecureRandom.uuid
      push(mutation('documents', doc_uuid, title: 'Chapter 1', body: '<p>It was a dark and stormy night</p>', edited_at: 2.days.ago))
      document = Document.find_by(uuid: doc_uuid)
      assert_equal [[Date.new(2026, 12, 18), 7]], credited(document)
      assert_equal 7, document.cached_word_count

      push(mutation('documents', doc_uuid, body: '<p>It was a dark and stormy night, and the rain fell</p>', edited_at: day_before))
      assert_equal [[Date.new(2026, 12, 18), 7], [Date.new(2026, 12, 19), 4]], credited(document)
      assert_no_enqueued_jobs(only: SaveDocumentRevisionJob) do
        push(mutation('documents', doc_uuid, body: '<p>It was a dark and stormy night, and the rain fell hard</p>', edited_at: day_before))
      end
      assert_equal [[Date.new(2026, 12, 18), 7], [Date.new(2026, 12, 19), 5]], credited(document)

      timeline = Timeline.create!(user: @user, name: 'History', skip_first_event: true)
      event_uuid = SecureRandom.uuid
      push(mutation('timeline_events', event_uuid, timeline_uuid: timeline.reload.uuid, title: 'The war', description: 'It began at dawn', edited_at: day_before))
      assert_equal [[Date.new(2026, 12, 19), 6]], credited(TimelineEvent.find_by(uuid: event_uuid))

      book_uuid = SecureRandom.uuid
      push(mutation('books', book_uuid, name: 'The Long Road', blurb: 'A journey home', edited_at: day_before))
      assert_equal [[Date.new(2026, 12, 19), 3]], credited(Book.find_by(uuid: book_uuid))
    end
  end

  test 'count_words false records the change without crediting its words' do
    push(value_mutation(@mira, 'one two three four', edited_at: Time.current, count_words: false))
    assert_equal 0, WordCountUpdate.where(entity: @mira).sum { |row| row.counted_words }

    doc_uuid = SecureRandom.uuid
    push(mutation('documents', doc_uuid, title: 'Old', body: '<p>written before signing in</p>', edited_at: Time.current, count_words: false))
    assert_equal 0, WordCountUpdate.where(entity: Document.find_by(uuid: doc_uuid)).sum { |row| row.counted_words }
  end

  test 'restoring a revision in a dated push does not count the restored words' do
    document = Document.create!(user: @user, title: 'Draft', body: '<p>one two three four five six</p>')
    document.reload
    push(mutation('documents', document.uuid, body: '<p>one</p>', edited_at: Time.current))
    push(mutation('documents', document.uuid, body: '<p>one two three four five six</p>', restored_from_revision: 'r1', edited_at: Time.current))
    assert_equal 0, WordCountUpdate.where(entity: document).sum { |row| row.counted_words }
    assert_equal 6, document.reload.cached_word_count
  end

  test 'a collaborator gets the words they write on a shared page' do
    theirs = Universe.create!(user: @other, name: 'Aster', privacy: 'private')
    Contributor.create!(universe: theirs, user: @user, email: @user.email)
    page = Character.create!(user: @other, name: 'Theirs', universe: theirs)

    push(value_mutation(page, 'written by a collaborator', edited_at: Time.current))
    assert_equal 4, WordCountUpdate.where(entity: page, user_id: @user.id).sum { |row| row.counted_words }
    assert_equal 0, WordCountUpdate.where(entity: page, user_id: @other.id).count
  end

  test 'manual adjustments are added, changed and deleted' do
    uuid = SecureRandom.uuid
    result, = push(mutation('word_counts', uuid, entity_type: 'ManualAdjustment', for_date: '2026-12-19', word_count: 500))
    assert_equal 'applied', result['status'], result.inspect
    row = WordCountUpdate.find_by(uuid: uuid)
    assert row.is_manual_adjustment?
    assert_equal 500, row.word_count
    assert_nil result['record']['entity_uuid']
    assert_equal 0, result['record']['starting_count']

    second, = push(mutation('word_counts', SecureRandom.uuid, for_date: '2026-12-19', word_count: -20))
    assert_equal 'applied', second['status']
    assert_equal 480, WordCountUpdate.words_written_on_date(@user, Date.new(2026, 12, 19))

    push(mutation('word_counts', uuid, word_count: 600, for_date: '2026-12-18'))
    assert_equal [600, Date.new(2026, 12, 18)], [row.reload.word_count, row.for_date]

    result, = push(mutation('word_counts', SecureRandom.uuid, for_date: 'yesterday', word_count: 5))
    assert_equal 'rejected', result['status']

    push(mutation('word_counts', uuid, op: 'delete'))
    assert_nil WordCountUpdate.find_by(uuid: uuid)
    _, tombstones = pull_all
    assert tombstones.any? { |t| t['collection'] == 'word_counts' && t['uuid'] == uuid }

    theirs = WordCountUpdate.create!(user: @other, entity_type: 'ManualAdjustment', entity_id: 99, for_date: Date.current, word_count: 5)
    result, = push(mutation('word_counts', theirs.reload.uuid, op: 'delete'))
    assert_equal 'rejected', result['status']
  end

  test 'writing counted before the account was linked is imported once, keeping the larger day' do
    @mira.reload
    uuid = SecureRandom.uuid
    result, = push(mutation('word_counts', uuid, entity_type: 'Character', entity_uuid: @mira.uuid, for_date: '2026-12-10', starting_count: 0, word_count: 120))
    assert_equal 'applied', result['status'], result.inspect
    assert_equal [[Date.new(2026, 12, 10), 120]], credited(@mira)

    # The server already has the 11th: a smaller import keeps it, a larger one wins
    WordCountUpdate.create!(user: @user, entity: @mira, for_date: Date.new(2026, 12, 11), starting_word_count: 120, word_count: 170)
    small, = push(mutation('word_counts', SecureRandom.uuid, entity_type: 'Character', entity_uuid: @mira.uuid, for_date: '2026-12-11', starting_count: 120, word_count: 140))
    assert_equal [[Date.new(2026, 12, 10), 120], [Date.new(2026, 12, 11), 50]], credited(@mira)
    assert small['client_uuid']
    refute_equal small['client_uuid'], small['uuid']

    push(mutation('word_counts', SecureRandom.uuid, entity_type: 'Character', entity_uuid: @mira.uuid, for_date: '2026-12-11', starting_count: 100, word_count: 180))
    assert_equal [[Date.new(2026, 12, 10), 120], [Date.new(2026, 12, 11), 80]], credited(@mira)

    secret = Character.create!(user: @other, name: 'Secret', privacy: 'private')
    result, = push(mutation('word_counts', SecureRandom.uuid, entity_type: 'Character', entity_uuid: secret.reload.uuid, for_date: '2026-12-11', starting_count: 0, word_count: 5))
    assert_equal 'rejected', result['status']
  end

  test 'the ledger pull covers the last 400 days of the person’s own rows' do
    recent = WordCountUpdate.create!(user: @user, entity: @mira, for_date: Date.current - 3, starting_word_count: 0, word_count: 10)
    WordCountUpdate.create!(user: @user, entity: @mira, for_date: Date.current - 500, starting_word_count: 0, word_count: 5)
    WordCountUpdate.create!(user: @other, entity_type: 'ManualAdjustment', entity_id: 7, for_date: Date.current, word_count: 5)

    changes, = pull_all
    assert_equal [recent.reload.uuid], changes['word_counts'].map { |row| row['uuid'] }
  end

  test 'me gives the time zone, and the app can set it only while the account is on the default' do
    get '/api/v1/me', headers: headers
    assert_equal 'America/Denver', json['time_zone']
    assert_equal true, json['time_zone_chosen']

    patch '/api/v1/me', params: { time_zone: 'Europe/London' }, headers: headers, as: :json
    assert_response :success
    assert_equal 'America/Denver', json['time_zone'], "a zone the person picked isn't changed"

    @user.update!(time_zone: 'UTC', time_zone_chosen_at: nil)
    get '/api/v1/me', headers: headers
    assert_equal false, json['time_zone_chosen']
    patch '/api/v1/me', params: { time_zone: 'America/Denver' }, headers: headers, as: :json
    assert_response :success
    assert_equal 'America/Denver', json['time_zone']
    assert_equal ZONE, @user.reload.time_zone

    patch '/api/v1/me', params: { time_zone: 'Mars/Olympus' }, headers: headers, as: :json
    assert_response :unprocessable_entity

    other_app = Doorkeeper::Application.create!(name: 'Someone else', uid: 'third-party', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: true)
    patch '/api/v1/me', params: { time_zone: 'Europe/London' }, headers: headers(token_for(@user, application: other_app)), as: :json
    assert_response :forbidden
  end
end
