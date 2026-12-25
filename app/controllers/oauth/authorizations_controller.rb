module Oauth
  # Doorkeeper's consent screen (/oauth/authorize), plus client metadata document support and
  # the user's choices of which universes to share and whether the app may edit.
  class AuthorizationsController < Doorkeeper::AuthorizationsController
    include ClientMetadataLookup

    layout 'application'

    before_action :grant_first_party_everything, only: [:new]
    before_action :load_consent_choices, only: [:new]
    before_action :apply_consent_choices, only: [:create]

    private

    # The official app skips the consent screen (Doorkeeper's skip_authorization) and always
    # reaches every universe, which offline sync needs.
    def grant_first_party_everything
      params.delete(:universe_scope) if Doorkeeper::Application.find_by(uid: params[:client_id].to_s)&.first_party?
    end

    def load_consent_choices
      @consent_universes = ApiPagePresenter.readable_scope(Universe, ApiCredential.session(current_user)).order(:name).to_a
    end

    # The form sends universe_mode / universe_ids[] / include_unassigned and an access level;
    # turn them into the universe_scope and scope Doorkeeper stores on the grant.
    def apply_consent_choices
      params[:universe_scope] = UniverseScope.from_form(
        user:               current_user,
        mode:               params[:universe_mode],
        universe_ids:       params[:universe_ids],
        include_unassigned: params[:include_unassigned]
      ).to_s

      requested = params[:requested_scope].to_s.split
      params[:scope] = params[:access] == 'edit' && requested.include?('write') ? 'read write' : 'read'
    end
  end
end
