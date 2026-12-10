module NotebookMcp
  class CreateDocument < BaseTool
    tool_name 'create_document'
    title 'Create document'
    description "Create a private document for the user from plain text (blank lines between paragraphs, # for headings)."
    input_schema(
      properties: {
        title:       { type: 'string' },
        text:        { type: 'string', description: 'The document body as plain text.' },
        synopsis:    { type: 'string', description: 'A short summary shown in document lists.' },
        universe_id: { type: 'integer' }
      },
      required: %w[title]
    )
    annotations(**WRITE, title: 'Create document')

    def self.run(credential, title:, text: '', synopsis: nil, universe_id: nil)
      user = credential.user
      document = user.documents.create!(
        title:       title.presence || 'Untitled document',
        body:        DocumentText.to_html(text),
        synopsis:    synopsis,
        universe_id: usable_universe_id!(credential, universe_id)
      )
      document.enqueue_debounced(DocumentMentionJob) if document.body.to_s.include?('[[')
      record!(credential, :create_document, document)

      ApiPagePresenter.document_summary(document.reload)
    end
  end
end
