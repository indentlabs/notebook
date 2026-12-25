module NotebookMcp
  # Shared plumbing for Notebook.ai's MCP tools: who's calling, JSON results, and turning
  # expected errors into tool errors the assistant can read and recover from.
  class BaseTool < MCP::Tool
    class UserError < StandardError; end

    READ_ONLY = { read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false }.freeze
    WRITE     = { read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false }.freeze

    class << self
      def call(server_context:, **args)
        credential = server_context[:credential]
        return error('Your Notebook.ai account could not be found.') unless credential&.user

        credential.track_write! if NotebookMcp::WRITE_TOOLS.include?(name.demodulize)
        result = run(credential, **args)
        result.is_a?(MCP::Tool::Response) ? result : ok(result)
      rescue UserError, PageWriter::Error, ApiUsageDay::LimitReached => e
        error(e.message)
      rescue ActiveRecord::RecordInvalid => e
        error(e.record.errors.full_messages.to_sentence)
      end

      def run(_credential, **_args)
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

      def readable_page!(credential, type, id)
        page = content_class!(type).find_by(id: id.to_i)
        unless page&.readable_by?(credential.user) && credential.covers?(page)
          raise UserError, "No #{type} with id #{id} that this connection can see."
        end

        page
      end

      def readable_universe!(credential, id)
        universe = Universe.find_by(id: id.to_i)
        unless universe&.readable_by?(credential.user) && credential.covers?(universe)
          raise UserError, "No universe with id #{id} that this connection can see."
        end

        universe
      end

      def readable_document!(credential, id)
        document = Document.find_by(id: id.to_i)
        unless document&.readable_by?(credential.user) && credential.covers?(document)
          raise UserError, "No document with id #{id} that this connection can see."
        end

        document
      end

      # A universe id the user may put things in, or nil for "no universe", within this connection's scope
      def usable_universe_id!(credential, universe_id)
        user        = credential.user
        universe_id = universe_id.blank? || universe_id.to_i.zero? ? nil : universe_id.to_i
        if universe_id && !(Universe.where(id: universe_id, user_id: user.id).exists? || user.contributable_universe_ids.include?(universe_id))
          raise UserError, "Universe #{universe_id} isn't one of yours or one you contribute to."
        end
        unless credential.covers_universe_id?(universe_id)
          raise UserError, universe_id ? "This connection can't use universe #{universe_id}." :
                                         'This connection can only add things inside its universes. Pass a universe_id.'
        end

        universe_id
      end

      def record!(credential, action, subject)
        ApiActivity.record!(credential, action, subject)
      end

      def page_type_enum
        Rails.application.config.content_types[:all].map(&:name)
      end
    end
  end
end
