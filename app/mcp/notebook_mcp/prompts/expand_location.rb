module NotebookMcp
  module Prompts
    class ExpandLocation < BasePrompt
      prompt_name 'expand_location'
      title 'Bring a location to life'
      description 'Flesh out a location with sensory details, history, inhabitants and story hooks that fit your world.'
      arguments [arg('location', "The location's name")]

      def self.text(args, credential)
        <<~TEXT
          Help me bring my location "#{args['location']}" to life.

          Find it with search, read it with get_page (include_blank_fields: true), and read its universe with
          get_universe_overview so your ideas fit the world. Then suggest: what it looks, sounds and smells like;
          its history; who lives or works there; how it connects to my existing characters and places; and three
          story hooks set there. Keep it consistent with what I've already written.

          Then offer to fill in the location's empty fields with the ideas I like (call get_page_schema to see them).
          #{saving_note(credential)}
        TEXT
      end
    end
  end
end
