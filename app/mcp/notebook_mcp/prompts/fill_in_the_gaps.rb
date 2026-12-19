module NotebookMcp
  module Prompts
    class FillInTheGaps < BasePrompt
      prompt_name 'fill_in_the_gaps'
      title 'Fill in a page\'s empty fields'
      description "Suggest answers for the fields you haven't filled in on a page, based on the rest of your notebook."
      arguments [
        arg('page', 'Name of the page (a character, location, item, ...)'),
        arg('type', 'Optional: the page type, like Character or Location, if the name is ambiguous', required: false)
      ]

      def self.text(args, credential)
        type = args['type'].present? ? " (a #{args['type']})" : ''
        <<~TEXT
          Help me fill in the empty fields on my Notebook.ai page "#{args['page']}"#{type}.

          Find it with search and read it with get_page using include_blank_fields: true. Read the pages it links
          to and its universe overview for context. For each empty field, suggest a short answer that fits what's
          already written, grouped by category. Skip fields that don't make sense for this page.

          #{saving_note(credential)} Save only the answers I pick, with update_page.
        TEXT
      end
    end
  end
end
