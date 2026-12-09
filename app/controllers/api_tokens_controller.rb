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

  private

  def api_key_params
    permitted = params.require(:api_key).permit(:name, :write_access)

    {
      name:   permitted[:name],
      scopes: permitted[:write_access] == '1' ? 'read write' : 'read'
    }
  end

  def load_tokens
    @api_keys = current_user.api_keys.active.order(created_at: :desc)
  end

  def set_page_metadata
    @sidenav_expansion = 'my account'
    @page_title        = 'API tokens'
    @navbar_color      = '#000000'
  end
end
