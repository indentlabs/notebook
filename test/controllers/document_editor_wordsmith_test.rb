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
    assert_select '.js-wordsmith-panel', 2 # panel in desktop + mobile sidebars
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

    # Synonyms, opposites, related words, rhymes, near rhymes and the two kinds of
    # names, in both copies of the panel
    assert_equal 14, response.body.scan('$store.wordsmith.swap(word)').size
  end

  test "the Wordsmith panel opens on the document checks" do
    user = users(:one)
    document = Document.create!(title: 'Draft', body: '<p>She ran constantly.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    assert_select '.js-wordsmith-panel h3', text: 'This document', count: 2
    # The checks themselves are listed by Alpine from the store
    assert_equal 2, response.body.scan('$store.wordsmith.openCheck(check.id)').size
    assert_equal 2, response.body.scan('$store.wordsmith.pickCheckItem(item.key)').size
  end

  test "Wordsmith knows where the writer's pages live, to open and link them" do
    user = users(:one)
    universe = Universe.create!(name: 'Testverse', user: user)
    document = Document.create!(title: 'Draft', body: '<p>Testverse is big.</p>', user: user)

    sign_in user
    get edit_document_path(document)

    assert_response :success
    assert response.body.include?(%("path":"#{universes_path}")), "linkable types should carry their path"
    assert response.body.include?(%(["Testverse",#{universe.id}])), "the page should be among the linkables"
    assert_equal 2, response.body.scan('js-wordsmith-page').size
  end

  # The text logic behind Wordsmith (find and replace in document_find_replace.js,
  # the document checks in document_checks.js) is tested under Node.
  Dir[Rails.root.join('test/javascript/*_test.js').to_s].sort.each do |test_file|
    test "the JavaScript tests in #{File.basename(test_file)} pass" do
      node = ENV.fetch('NODE', 'node')
      skip 'node is not installed' unless system(node, '--version', out: File::NULL, err: File::NULL)

      output, status = Open3.capture2e(node, '--test', test_file)
      assert status.success?, "#{File.basename(test_file)} failed:\n#{output}"
    end
  end
end
