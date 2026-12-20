module Oauth
  # Dynamic Client Registration (RFC 7591) at POST /oauth/register, used by MCP clients
  # that don't identify themselves with a Client ID Metadata Document.
  class RegistrationsController < ActionController::API
    def create
      render json: OauthClientRegistration.register!(registration_params), status: :created
    rescue OauthClientRegistration::Invalid, ActiveRecord::RecordInvalid => e
      render json: { error: 'invalid_client_metadata', error_description: e.message }, status: :bad_request
    end

    private

    def registration_params
      params.permit(:client_name, :client_uri, :token_endpoint_auth_method, :scope,
                    redirect_uris: [], grant_types: [], response_types: [])
    end
  end
end
