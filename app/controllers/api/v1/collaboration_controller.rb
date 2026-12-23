module Api
  module V1
    # Universe collaboration for the mobile app: the same people, invites and rules as the
    # website's contributors panel (ContributorsController, ContributorInvitesController) and its
    # Collaboration page (DataController#collaboration). See docs/mobile_sync.md, "Collaboration".
    #
    #   GET    /api/v1/collaboration                       shared universes and their people
    #   POST   /api/v1/universes/:universe_id/contributors  invite by email (owner)
    #   POST   /api/v1/contributors/:id/resend              send a pending invite again (owner)
    #   DELETE /api/v1/contributors/:id                     remove someone (owner) or leave
    #   GET    /api/v1/universe_invite?token=...            what an invite link is for
    #   POST   /api/v1/universe_invite/accept {token}       accept it as the signed-in user
    #
    # Inviting, removing and accepting send email and notifications for the person, so only the
    # official app (or the site itself) can do them, not third-party tokens.
    class CollaborationController < ApiController
      before_action :require_first_party!, except: [:index]
      before_action :set_contributor, only: [:resend, :destroy]
      before_action :set_invite, only: [:show_invite, :accept_invite]

      def index
        owned_ids        = Contributor.where(universe_id: @current_api_user.universes.select(:id)).distinct.pluck(:universe_id)
        contributing_ids = Contributor.where(user_id: @current_api_user.id).pluck(:universe_id)
        universes        = Universe.where(id: owned_ids + contributing_ids).includes(:user, contributors: :user).to_a
        universes.select! { |universe| @credential.covers?(universe) }
        @universe_uuids = SyncBackfill.uuids_for(Universe, universes.map(&:id))

        render json: { universes: universes.sort_by { |u| [u.user_id == @current_api_user.id ? 0 : 1, u.name.to_s.downcase] }.map { |u| universe_json(u) } }
      end

      def create
        universe = find_universe(params[:universe_id])
        return render_api_error(:not_found, 'not_found', 'Universe not found') unless universe && universe.readable_by?(@current_api_user) && @credential.covers?(universe)
        return render_api_error(:forbidden, 'forbidden', 'Only the universe owner can add contributors.') unless universe.user_id == @current_api_user.id

        email = params[:email].to_s.strip.downcase
        return render_api_error(:unprocessable_entity, 'invalid_email', 'Enter an email address.') unless email.match?(URI::MailTo::EMAIL_REGEXP)
        return render_api_error(:unprocessable_entity, 'own_universe', "That's your own address.") if email == @current_api_user.email.to_s.downcase
        return render_api_error(:unprocessable_entity, 'already_contributor', 'This user is already a contributor.') if universe.contributors.exists?(email: email) || universe.contributors.where(user_id: User.where(email: email).select(:id)).exists?

        ContributorService.invite_contributor_to_universe(universe: universe, email: email)
        contributor = universe.contributors.where(email: email).order(:id).last
        return render_api_error(:unprocessable_entity, 'invalid', 'Failed to add contributor. Please try again.') unless contributor

        render json: { contributor: contributor_json(contributor, owner: true) }, status: :created
      end

      def resend
        return render_api_error(:forbidden, 'forbidden', "You don't have permission to do that.") unless @universe.user_id == @current_api_user.id
        return render_api_error(:unprocessable_entity, 'already_accepted', 'That invitation has already been accepted.') unless @contributor.pending?

        ContributorService.send_invite_email_to(contributor: @contributor)
        render json: { contributor: contributor_json(@contributor, owner: true) }
      end

      def destroy
        unless @universe.user_id == @current_api_user.id || @contributor.user_id == @current_api_user.id
          return render_api_error(:forbidden, 'forbidden', "You don't have permission to remove that contributor.")
        end

        left = @contributor.user_id == @current_api_user.id
        ContributorService.remove_contributor(contributor: @contributor)
        render json: { removed: true, left: left }
      end

      def show_invite
        render json: { invite: invite_json }
      end

      def accept_invite
        status = invite_status
        return render json: { invite: invite_json } unless status == 'pending'
        return render_api_error(:gone, 'invite_used', invalid_invite_message) unless @invite.accept!(@current_api_user)

        render json: { invite: invite_json.merge(status: 'accepted') }
      end

      private

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can manage contributors.')
      end

      def find_universe(id)
        Syncable.valid_uuid?(id.to_s) ? Universe.find_by(uuid: id.to_s.downcase) : Universe.find_by(id: id.to_i)
      end

      def set_contributor
        @contributor = Contributor.find_by(id: params[:id])
        @universe    = @contributor&.universe
        return if @universe && @credential.covers?(@universe) &&
                  (@universe.user_id == @current_api_user.id || @contributor.user_id == @current_api_user.id || Contributor.where(universe_id: @universe.id, user_id: @current_api_user.id).exists?)

        render_api_error(:not_found, 'not_found', 'Contributor not found')
      end

      def set_invite
        @invite = Contributor.pending_invite_for_token(params[:token])
        render_api_error(:not_found, 'invite_invalid', invalid_invite_message) if @invite.nil? || @invite.universe.nil?
      end

      # pending (can be accepted), own_universe or already_contributor
      def invite_status
        universe = @invite.universe
        return 'own_universe' if universe.user_id == @current_api_user.id
        return 'already_contributor' if Contributor.where(universe_id: universe.id, user_id: @current_api_user.id).exists?

        'pending'
      end

      def invite_json
        universe = @invite.universe
        {
          status:   invite_status,
          universe: { uuid: SyncBackfill.uuids_for(Universe, [universe.id])[universe.id], id: universe.id, name: universe.name },
          owner:    user_json(universe.user),
          email:    @invite.email
        }
      end

      def universe_json(universe)
        owner = universe.user_id == @current_api_user.id
        {
          uuid:         @universe_uuids[universe.id],
          id:           universe.id,
          name:         universe.name,
          role:         owner ? 'owner' : 'contributor',
          owner:        user_json(universe.user),
          # Pending invites are the owner's business (their addresses aren't shown to others)
          contributors: universe.contributors.sort_by(&:id).reject { |c| !owner && c.pending? }.map { |c| contributor_json(c, owner: owner) }
        }
      end

      # Pending invites show their address only to the owner, as on the website.
      def contributor_json(contributor, owner:)
        {
          id:         contributor.id,
          pending:    contributor.pending?,
          user:       user_json(contributor.user),
          email:      (contributor.email if owner && contributor.pending?),
          you:        contributor.user_id.present? && contributor.user_id == @current_api_user.id,
          created_at: contributor.created_at&.iso8601(3)
        }
      end

      def invalid_invite_message
        "That invitation link has expired or already been used. Ask the universe's owner to send a new one."
      end
    end
  end
end
