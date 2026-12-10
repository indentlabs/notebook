module NotebookMcp
  module Prompts
    # Starter prompts the MCP server offers (prompts/list), so a new user can try something useful
    # in their first minute. Each one turns a few arguments into instructions for the assistant,
    # which then uses the normal tools; prompts never touch data themselves.
    class BasePrompt < MCP::Prompt
      class << self
        def template(args, server_context: nil)
          args = (args || {}).transform_keys(&:to_s)
          credential = server_context && server_context[:credential]
          MCP::Prompt::Result.new(
            description: description,
            messages: [MCP::Prompt::Message.new(role: 'user', content: MCP::Content::Text.new(text(args, credential)))]
          )
        end

        private

        def text(_args, _credential)
          raise NotImplementedError
        end

        def arg(name, description, required: true)
          MCP::Prompt::Argument.new(name: name, description: description, required: required)
        end

        # What to say about saving changes, depending on whether this connection may edit
        def saving_note(credential)
          if credential&.can_write?
            'Before you change or create anything in my notebook, show me what you plan to save and wait for my OK.'
          else
            "This connection is view only, so don't try to save anything. If something should change, tell me and I'll do it on Notebook.ai."
          end
        end
      end
    end
  end
end
