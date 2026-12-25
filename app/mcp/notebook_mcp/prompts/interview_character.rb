module NotebookMcp
  module Prompts
    class InterviewCharacter < BasePrompt
      prompt_name 'interview_character'
      title 'Interview a character'
      description 'Talk to one of your characters in their own voice, based on everything on their page, to discover new details.'
      arguments [arg('character', "The character's name")]

      def self.text(args, credential)
        <<~TEXT
          I want to interview my character "#{args['character']}" from my Notebook.ai notebook.

          Find them with search and read their page with get_page, plus the pages linked from it that matter
          (family, friends, enemies, home). Then answer my questions in character, in their voice, staying true
          to what's written. When I ask about something their page doesn't cover, improvise in a way that fits
          and mark it with [new] so I can tell it apart.

          When we finish, list the [new] details as suggested additions to their page.
          #{saving_note(credential)}

          Start by introducing yourself in character in two or three sentences, then wait for my first question.
        TEXT
      end
    end
  end
end
