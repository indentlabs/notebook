require 'test_helper'
require 'open3'

class DocumentEditorWordsmithTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "document editor includes the Wordsmith panel" do
    user = users(:one)
    document = Document.create!(title: 'Draft', body: '<p>She ran constantly.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    assert_response :success
    assert_select '[data-tooltip="Wordsmith"]', 2 # desktop + mobile toggle tabs
    assert_equal 2, response.body.scan('Find the right word').size # panel in desktop + mobile sidebars
  end

  test "both copies of the Wordsmith panel have find and replace" do
    user = users(:one)
    document = Document.create!(title: 'Draft', body: '<p>She ran constantly.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    assert_response :success
    assert_select '.js-wordsmith-panel', 2
    assert_select '.js-wordsmith-panel input.js-wordsmith-search', 2
    assert_select '.js-wordsmith-panel input.js-wordsmith-replace', 2
    assert_select '.js-wordsmith-panel button[aria-label="Next match"]', 2
    assert_select '.js-wordsmith-panel button[aria-label="Previous match"]', 2
  end

  test "every result word in the Wordsmith panel can be swapped into the document" do
    user = users(:one)
    document = Document.create!(title: 'Draft', body: '<p>She ran constantly.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    # Synonyms, opposites, related words, rhymes and near rhymes, in both copies of the panel
    assert_equal 10, response.body.scan('$store.wordsmith.swap(word)').size
  end

  # The text matching behind find and replace (app/assets/javascripts/document_find_replace.js)
  # is tested under Node in test/javascript/document_find_replace_test.js.
  test "the find and replace JavaScript tests pass" do
    node = ENV.fetch('NODE', 'node')
    skip 'node is not installed' unless system(node, '--version', out: File::NULL, err: File::NULL)

    test_file = Rails.root.join('test/javascript/document_find_replace_test.js').to_s
    output, status = Open3.capture2e(node, '--test', test_file)
    assert status.success?, "document_find_replace_test.js failed:\n#{output}"
  end
end
