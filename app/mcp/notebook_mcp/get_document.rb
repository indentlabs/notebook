module NotebookMcp
  class GetDocument < BaseTool
    MAX_CHARS = 60_000

    tool_name 'get_document'
    title 'Get document'
    description "A document's text, as plain text with blank lines between paragraphs and # for headings. " \
                "Long documents come back in parts: pass the returned next_offset to read on."
    input_schema(
      properties: {
        id:     { type: 'integer' },
        offset: { type: 'integer', description: 'Character position to start from. Default 0.' }
      },
      required: ['id']
    )
    annotations(**READ_ONLY)

    def self.run(credential, id:, offset: 0)
      user = credential.user
      document = readable_document!(credential, id)
      record!(credential, :get_document, document) if offset.to_i.zero?
      text     = ApiPagePresenter.document_text(document)
      offset   = offset.to_i.clamp(0, text.length)
      part     = text[offset, MAX_CHARS]
      next_at  = offset + part.length

      ApiPagePresenter.document_summary(document).merge(
        notes:       (document.notes_text.presence if document.user_id == user.id),
        text:        part,
        offset:      offset,
        total_chars: text.length,
        next_offset: next_at < text.length ? next_at : nil
      ).compact
    end
  end
end
