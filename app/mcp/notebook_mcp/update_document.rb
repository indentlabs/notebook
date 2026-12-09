module NotebookMcp
  class UpdateDocument < BaseTool
    tool_name 'update_document'
    title 'Update document'
    description "Change a document's title, synopsis or universe, and either append text to the end or replace " \
                "the whole text. Every change is kept in the document's revision history on the website."
    input_schema(
      properties: {
        id:           { type: 'integer' },
        title:        { type: 'string' },
        synopsis:     { type: 'string' },
        universe_id:  { type: 'integer', description: '0 removes it from its universe.' },
        append_text:  { type: 'string', description: 'Plain text to add to the end of the document.' },
        replace_text: { type: 'string', description: 'Plain text that replaces the whole document. Read it with get_document first.' }
      },
      required: ['id']
    )
    annotations(**WRITE, title: 'Update document')

    def self.run(credential, id:, title: nil, synopsis: nil, universe_id: nil, append_text: nil, replace_text: nil)
      user = credential.user
      document = readable_document!(credential, id)
      raise UserError, "Only the owner of \"#{document.title}\" can edit it." unless document.updatable_by?(user)
      raise UserError, 'Pass append_text or replace_text, not both.' if append_text && replace_text

      changes = {}
      changes[:title]       = title if title.present?
      changes[:synopsis]    = synopsis unless synopsis.nil?
      changes[:universe_id] = usable_universe_id!(credential, universe_id) unless universe_id.nil?
      changes[:body]        = DocumentText.to_html(replace_text) unless replace_text.nil?
      changes[:body]        = document.body.to_s + DocumentText.to_html(append_text) if append_text.present?
      raise UserError, 'Nothing to change.' if changes.empty?

      document.update!(changes)
      record!(credential, :update_document, document)
      document.enqueue_debounced(DocumentMentionJob) if document.saved_change_to_body? && document.body.to_s.include?('[[')

      ApiPagePresenter.document_summary(document.reload).merge(total_chars: ApiPagePresenter.document_text(document).length)
    end
  end
end
