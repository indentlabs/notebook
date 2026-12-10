require 'test_helper'

class DocumentStyleAnalysisTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @author = users(:one)
    @reader = users(:two)
  end

  def analyzed_document(body)
    document = Document.create!(user: @author, title: 'Story', body: body, privacy: 'public')
    DocumentAnalysis.create!(
      document: document, word_count: 10, sentence_count: 2, paragraph_count: 1,
      most_used_words: [], most_used_adjectives: [], most_used_nouns: [], most_used_verbs: [], most_used_adverbs: [],
      queued_at: 1.minute.ago, completed_at: Time.current
    )
    document
  end

  test "the colorized view shows text written as markup as text" do
    document = analyzed_document('<p>She typed &lt;b onclick="unsafe()"&gt;hello&lt;/b&gt; into the box.</p>')

    sign_in @reader
    get "/documents/#{document.id}/analysis/style"

    assert_response :success
    assert_includes response.body, '&lt;b onclick=&quot;unsafe()&quot;&gt;hello&lt;/b&gt;'
    assert_not_includes response.body, '<b onclick='
  end

  test "the colorized view keeps line breaks between paragraphs" do
    document = analyzed_document('<p>First line.</p><p>Second line.</p>')

    sign_in @reader
    get "/documents/#{document.id}/analysis/style"

    assert_response :success
    assert_select 'span.sentence br'
  end
end
