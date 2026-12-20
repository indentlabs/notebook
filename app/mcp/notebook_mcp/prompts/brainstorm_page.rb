module NotebookMcp
  module Prompts
    class BrainstormPage < BasePrompt
      prompt_name 'brainstorm_page'
      title 'Brainstorm something new for a universe'
      description 'Develop a new character, place, creature or anything else that fits an existing universe, then save it as a page.'
      arguments [
        arg('type', 'What to create, like Character, Location, Creature or Religion'),
        arg('universe', 'Name of the universe it belongs in'),
        arg('idea', 'Optional: a starting idea, like "a disgraced court astronomer"', required: false)
      ]

      def self.text(args, credential)
        idea = args['idea'].present? ? "Start from this idea: #{args['idea']}.\n\n" : ''
        <<~TEXT
          Let's brainstorm a new #{args['type']} for my Notebook.ai universe "#{args['universe']}".

          #{idea}Read the universe with get_universe_overview first so it fits the world, and check get_page_schema
          for #{args['type']} to see which fields I use. Offer me three different directions in a few lines each,
          then develop the one I choose, tying it to existing pages where it makes sense.

          #{saving_note(credential)} When I'm happy, create it with create_page in that universe and link it to
          the related pages.
        TEXT
      end
    end
  end
end
