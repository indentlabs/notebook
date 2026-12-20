module NotebookMcp
  module Prompts
    class ContinuityCheck < BasePrompt
      prompt_name 'continuity_check'
      title 'Check a universe for contradictions'
      description 'Read through a universe and list facts that contradict each other, like ages, dates, relationships or places.'
      arguments [
        arg('universe', 'Name of the universe to check'),
        arg('focus', 'Optional: something to focus on, like "the timeline" or "Mira Voss"', required: false)
      ]

      def self.text(args, credential)
        focus = args['focus'].present? ? "Pay special attention to #{args['focus']}.\n\n" : ''
        <<~TEXT
          Check my Notebook.ai universe "#{args['universe']}" for continuity problems.

          Find it with list_universes, load it with get_universe_overview, then read the pages, timelines and
          documents that matter with get_page and get_document. Look for contradictions: ages and dates that
          don't add up, relationships described differently on different pages, places that move, rules of
          magic or technology that are broken, and events in the wrong order.

          #{focus}List each problem with the pages involved, quoting the conflicting lines, and suggest how to
          fix it. If everything is consistent, say so and mention anything that's vague enough to cause trouble later.

          #{saving_note(credential)}
        TEXT
      end
    end
  end
end
