module NotebookMcp
  class WhoAmI < BaseTool
    tool_name 'whoami'
    title 'Who am I'
    description "The signed-in Notebook.ai user, their plan, and which page types they can create."
    input_schema(properties: {})
    annotations(**READ_ONLY)

    def self.run(credential)
      user = credential.user
      {
        id:       user.id,
        name:     user.display_name,
        username: user.username,
        premium:  user.on_premium_plan?,
        access:   credential.can_write? ? 'view and edit' : 'view only',
        universes: credential.universe_scope.describe,
        page_types: Rails.application.config.content_types[:all].map { |klass|
          { type: klass.name, can_create: user.can_create?(klass) }
        }
      }
    end
  end
end
