module Api
  module V1
    # Offline sync for the Notebook.ai mobile app (see docs/mobile_sync.md).
    #
    #   GET  /api/v1/sync/pull   ?cursor=<n>&limit=<1..1000>[&universe_uuid=<uuid>]
    #   POST /api/v1/sync/push   { mutations: [ ... up to 100 ... ] }
    #
    # Sync covers every universe the user can reach, so it needs a token for all universes
    # (the official app always has one), not one limited to some universes.
    class SyncController < ApiController
      before_action :require_full_universe_scope!

      def pull
        universe = nil
        if params[:universe_uuid].present?
          universe = Universe.find_by(uuid: params[:universe_uuid].to_s.downcase)
          accessible = universe && (universe.user_id == @current_api_user.id || Contributor.where(universe_id: universe.id, user_id: @current_api_user.id).exists?)
          return render_api_error(:not_found, 'not_found', 'Universe not found') unless accessible
        end

        render json: SyncFeed.new(user: @current_api_user, cursor: params[:cursor], limit: params[:limit], universe: universe).call
      end

      def push
        mutations = params[:mutations]
        unless mutations.is_a?(Array)
          return render_api_error(:unprocessable_entity, 'invalid', 'Send { "mutations": [...] }.')
        end
        if mutations.size > SyncPush::MAX_MUTATIONS
          return render_api_error(:unprocessable_entity, 'too_many_mutations', "Send at most #{SyncPush::MAX_MUTATIONS} mutations per push.")
        end

        pusher  = SyncPush.new(credential: @credential)
        results = pusher.call(mutations)
        @updates_used_this_request += pusher.applied_count

        render json: { results: results }
      end

      private

      def require_full_universe_scope!
        return if @credential.universe_scope.everything?

        render_api_error(:forbidden, 'insufficient_scope', 'Sync needs access to all universes. Connect again and allow every universe.')
      end
    end
  end
end
