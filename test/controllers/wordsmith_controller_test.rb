require 'test_helper'

class WordsmithControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  FIXTURES = Rails.root.join('test', 'fixtures', 'files', 'wordsmith')

  test "requires sign in" do
    get wordsmith_lookup_path(q: 'grief')
    assert_redirected_to new_user_session_path
  end

  test "reports when the dictionary hasn't been imported" do
    sign_in users(:one)
    get wordsmith_lookup_path(q: 'grief')

    assert_response :success
    assert_equal({ 'available' => false }, response.parsed_body)
  end

  test "looks up words" do
    Wordsmith::Importer.new(
      wordnet_dir: FIXTURES.join('dict').to_s,
      cmu_file:    FIXTURES.join('cmu.js').to_s,
      moby_file:   FIXTURES.join('moby.txt').to_s,
      logger:      Logger.new(nil)
    ).import!

    sign_in users(:one)
    get wordsmith_lookup_path(q: 'Grief')

    assert_response :success
    body = response.parsed_body
    assert body['available']
    assert body['found']
    assert_equal 'grief', body['word']
    assert_equal %w(heartache heartbreak), body['senses'].first['synonyms']
  end

  test "tells the editor how words sound" do
    Wordsmith::Importer.new(
      wordnet_dir: FIXTURES.join('dict').to_s,
      cmu_file:    FIXTURES.join('cmu.js').to_s,
      moby_file:   FIXTURES.join('moby.txt').to_s,
      logger:      Logger.new(nil)
    ).import!

    sign_in users(:one)
    post wordsmith_sounds_path, params: { words: ['Grief', 'belief', "grief's", 'explain', 'zzyzx'] }, as: :json

    assert_response :success
    sounds = response.parsed_body['sounds']
    assert_equal %w(belief explain grief), sounds.keys.sort
    assert_equal({ 'syllables' => 1, 'stress' => '1', 'rhyme' => 'IY F' }, sounds['grief'].slice('syllables', 'stress', 'rhyme'))
    assert_equal '01', sounds['belief']['stress']
    assert_equal sounds['grief']['rhyme'], sounds['belief']['rhyme']
  end

  test "sounds need sign in and a list of words" do
    post wordsmith_sounds_path, params: { words: ['grief'] }, as: :json
    assert_response :unauthorized

    sign_in users(:one)
    post wordsmith_sounds_path, params: { words: 'grief' }, as: :json
    assert_response :success
    assert_equal({}, response.parsed_body['sounds'])
  end

  test "a writer keeps their own words to watch" do
    user = users(:one)
    sign_in user

    post wordsmith_watch_words_path, params: { word: '  Shrugged ' }, as: :json
    assert_response :success
    assert_equal %w(shrugged), response.parsed_body['words']

    # Adding it again changes nothing
    post wordsmith_watch_words_path, params: { word: 'shrugged' }, as: :json
    post wordsmith_watch_words_path, params: { word: 'a moment' }, as: :json
    assert_equal ['a moment', 'shrugged'], response.parsed_body['words']
    assert_equal 2, user.wordsmith_watch_words.count

    delete wordsmith_watch_words_path, params: { word: 'Shrugged' }, as: :json
    assert_response :success
    assert_equal ['a moment'], response.parsed_body['words']
  end

  test "words to watch belong to one writer and have limits" do
    users(:two).wordsmith_watch_words.create!(word: 'theirs')
    sign_in users(:one)

    delete wordsmith_watch_words_path, params: { word: 'theirs' }, as: :json
    assert_equal 1, users(:two).wordsmith_watch_words.count

    post wordsmith_watch_words_path, params: { word: '' }, as: :json
    assert_response :unprocessable_entity

    post wordsmith_watch_words_path, params: { word: 'x' * (WordsmithWatchWord::MAX_LENGTH + 1) }, as: :json
    assert_response :unprocessable_entity
    assert_equal 0, users(:one).wordsmith_watch_words.count
  end

  test "words to watch require sign in" do
    post wordsmith_watch_words_path, params: { word: 'shrugged' }, as: :json
    assert_response :unauthorized
    assert_equal 0, WordsmithWatchWord.count
  end

  test "the document editor carries the writer's words to watch" do
    user = users(:one)
    user.wordsmith_watch_words.create!(word: 'shrugged')
    document = Document.create!(title: 'Draft', body: '<p>She shrugged.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    assert_select '.js-wordsmith-panel[data-watch-words=?]', '["shrugged"]', 2
  end
end
