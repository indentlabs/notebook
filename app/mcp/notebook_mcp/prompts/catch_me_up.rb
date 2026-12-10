module NotebookMcp
  module Prompts
    class CatchMeUp < BasePrompt
      prompt_name 'catch_me_up'
      title 'Catch me up on a universe'
      description 'A quick briefing on one of your universes: its main characters, places, conflicts and loose ends.'
      arguments [arg('universe', 'Name of the universe')]

      def self.text(args, _credential)
        <<~TEXT
          Catch me up on my Notebook.ai universe "#{args['universe']}".

          Find it with list_universes, then use get_universe_overview and read the most important pages with get_page.
          Give me a short briefing: what the world is, the main characters and what they want, key places,
          the central conflicts, and loose ends or empty areas I might want to work on next.
          Name the pages you're drawing from so I can find them.
        TEXT
      end
    end
  end
end
