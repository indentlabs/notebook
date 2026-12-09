module NotebookMcp
  # Shared plumbing for Notebook.ai's MCP tools: who's calling, JSON results, and turning
  # expected errors into tool errors the assistant can read and recover from.
  class BaseTool < MCP::Tool
    class UserError < StandardError; end

    READ_ONLY = { read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false }.freeze
    WRITE     = { read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false }.freeze

    class << self
      def call(server_context:, **args)
        user  = User.find_by(id: server_context[:user_id])
        return error('Your Notebook.ai account could not be found.') unless user

        result = run(user, **args)
        result.is_a?(MCP::Tool::Response) ? result : ok(result)
      rescue UserError, PageWriter::Error => e
        error(e.message)
      rescue ActiveRecord::RecordInvalid => e
        error(e.record.errors.full_messages.to_sentence)
      end

      def run(_user, **_args)
        raise NotImplementedError
      end

      private

      def ok(data)
        MCP::Tool::Response.new([{ type: 'text', text: JSON.pretty_generate(data.as_json) }])
      end

      def error(message)
        MCP::Tool::Response.new([{ type: 'text', text: message }], error: true)
      end

      def content_class!(type)
        PageWriter.content_class(type) ||
          raise(UserError, "Unknown page type \"#{type}\". Types: #{Rails.application.config.content_types[:all].map(&:name).join(', ')}")
      end

      def readable_page!(user, type, id)
        page = content_class!(type).find_by(id: id.to_i)
        raise UserError, "No #{type} with id #{id} that you can see." unless page&.readable_by?(user)

        page
      end

      def readable_universe!(user, id)
        universe = Universe.find_by(id: id.to_i)
        raise UserError, "No universe with id #{id} that you can see." unless universe&.readable_by?(user)

        universe
      end

      def readable_document!(user, id)
        document = Document.find_by(id: id.to_i)
        raise UserError, "No document with id #{id} that you can see." unless document&.readable_by?(user)

        document
      end

      def usable_universe_id!(user, universe_id)
        return nil if universe_id.blank? || universe_id.to_i.zero?
        return universe_id.to_i if Universe.where(id: universe_id.to_i, user_id: user.id).exists? ||
                                   user.contributable_universe_ids.include?(universe_id.to_i)

        raise UserError, "Universe #{universe_id} isn't one of yours or one you contribute to."
      end

      def page_type_enum
        Rails.application.config.content_types[:all].map(&:name)
      end
    end
  end
end
