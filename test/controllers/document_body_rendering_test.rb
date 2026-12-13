require 'test_helper'

class DocumentBodyRenderingTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  UNSAFE = '<p>Story text</p><script>window.__unsafe = 1</script><img src="https://example.com/a.png" onerror="window.__unsafe = 1"><a href="javascript:window.__unsafe=1">link</a>'

  setup do
    @author = users(:one)
    @reader = users(:two)
    @document = Document.create!(user: @author, title: 'Story', body: '<p>Story text</p>', privacy: 'public')
    # Bodies saved before sanitizing on save existed
    @document.update_column(:body, UNSAFE)
  end

  def assert_body_cleaned
    assert_response :success
    assert_includes response.body, 'Story text'
    assert_not_includes response.body, '<script>window.__unsafe'
    assert_not_includes response.body, 'onerror="window.__unsafe'
    assert_not_includes response.body, 'javascript:window.__unsafe'
    assert_includes response.body, '<img src="https://example.com/a.png">'
  end

  test "saving a document cleans its body" do
    cleaned = '<p>Story text</p><img src="https://example.com/a.png"><a>link</a>'

    created = Document.create!(user: @author, title: 'New', body: UNSAFE)
    assert_equal cleaned, created.reload.body

    created.update!(body: '<p>Draft</p>')
    created.update!(body: UNSAFE)
    assert_equal cleaned, created.reload.body
  end

  test "the public document page cleans bodies saved before" do
    sign_in @reader
    get document_path(@document)
    assert_body_cleaned
  end

  test "the printable page cleans bodies saved before" do
    sign_in @author
    get printable_document_path(@document)
    assert_body_cleaned
  end

  test "the editor cleans bodies saved before" do
    sign_in @author
    get edit_document_path(@document)
    assert_body_cleaned
  end

  test "the revision page cleans bodies saved before" do
    revision = @document.document_revisions.create!(title: 'Story', body: '<p>Story text</p>', cached_word_count: 2)
    revision.update_column(:body, UNSAFE)

    sign_in @author
    get document_document_revision_path(@document, revision)
    assert_body_cleaned
  end

  test "page links in bodies still render" do
    character = Character.create!(user: @author, name: 'Bob the Brave', privacy: 'public')
    @document.update!(body: "<p>Meet [[Character-#{character.id}]].</p>")

    sign_in @reader
    get document_path(@document)
    assert_response :success
    assert_select 'a.content_link', text: 'Bob the Brave'
  end

  test "pages send a Content-Security-Policy" do
    get root_path
    csp = response.headers['Content-Security-Policy']
    assert_includes csp, "object-src 'none'"
    assert_includes csp, "base-uri 'self'"
    assert_includes csp, "frame-ancestors 'self'"
  end
end
