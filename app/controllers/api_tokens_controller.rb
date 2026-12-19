# Account settings page where people create and revoke personal access tokens for the
# API and the MCP server.
class ApiTokensController < ApplicationController
  before_action :authenticate_user!
  before_action :set_page_metadata

  def index
    load_tokens
    @api_key = current_user.api_keys.build(scopes: 'read')
  end

  def create
    @api_key = current_user.api_keys.build(api_key_params)

    if @api_key.save
      # Shown on this response only. Rendering rather than redirecting keeps the token
      # out of the flash, which is stored in the session cookie.
      @new_token = @api_key.plaintext_token
      @api_key   = current_user.api_keys.build(scopes: 'read')
      load_tokens
      render :index, status: :created
    else
      load_tokens
      render :index, status: :unprocessable_entity
    end
  end

  def destroy
    api_key = current_user.api_keys.find(params[:id])
    api_key.revoke!

    redirect_to api_tokens_path, notice: "Revoked \"#{api_key.name}\". Anything using it will stop working right away."
  end

  # Disconnects an app connected through OAuth (e.g. Claude or ChatGPT) by revoking its tokens.
  def disconnect_app
    application = connected_apps.find(params[:id])
    Doorkeeper::AccessToken.revoke_all_for(application.id, current_user)
    Doorkeeper::AccessGrant.where(application_id: application.id, resource_owner_id: current_user.id, revoked_at: nil)
                           .update_all(revoked_at: Time.current)

    redirect_to api_tokens_path, notice: "Disconnected #{application.name}."
  end

  private

  def connected_apps
    Doorkeeper::Application.where(
      id: Doorkeeper::AccessToken.where(resource_owner_id: current_user.id, revoked_at: nil).select(:application_id)
    )
  end

  def api_key_params
    permitted = params.require(:api_key).permit(:name, :access, :write_access)
    write     = permitted[:access] == 'edit' || permitted[:write_access] == '1'

    {
      name:           permitted[:name],
      scopes:         write ? 'read write' : 'read',
      universe_scope: UniverseScope.from_form(
        user:               current_user,
        mode:               params[:universe_mode] || 'all',
        universe_ids:       params[:universe_ids],
        include_unassigned: params.fetch(:include_unassigned, '1')
      ).to_s
    }
  end

  def load_tokens
    @api_keys       = current_user.api_keys.active.order(created_at: :desc)
    @connected_apps = connected_apps.order(:name).to_a
    @universes      = ApiPagePresenter.readable_scope(Universe, ApiCredential.session(current_user)).order(:name).to_a

    recent = current_user.api_activities.order(created_at: :desc).limit(500).to_a
    @activity_by_app   = recent.select(&:oauth_application_id).group_by(&:oauth_application_id).transform_values { |a| a.first(10) }
    @activity_by_token = recent.select(&:api_key_id).group_by(&:api_key_id).transform_values { |a| a.first(10) }
    @usage             = ApiUsageDay.summary_for(current_user)
    @app_tokens        = Doorkeeper::AccessToken.where(resource_owner_id: current_user.id, revoked_at: nil)
                                                .order(created_at: :desc).group_by(&:application_id)
  end

  def set_page_metadata
    @sidenav_expansion = 'my account'
    @page_title        = 'API tokens'
    @navbar_color      = '#000000'
  end
end
