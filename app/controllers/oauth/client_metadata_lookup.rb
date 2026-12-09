module Oauth
  # Before Doorkeeper looks up the client, make sure a client identified by a Client ID Metadata
  # Document URL exists (see OauthClientRegistration), and that any requested `resource`
  # (RFC 8707) is this site, the only resource we issue tokens for.
  module ClientMetadataLookup
    extend ActiveSupport::Concern

    included do
      before_action :load_client_from_metadata_document
      before_action :check_requested_resource
    end

    private

    def load_client_from_metadata_document
      client_id = params[:client_id].to_s
      return unless OauthClientRegistration.metadata_document_url?(client_id)

      OauthClientRegistration.application_for_metadata_document!(client_id)
    rescue OauthClientRegistration::Invalid, ActiveRecord::RecordInvalid => e
      Rails.logger.warn "[OAuth] Client metadata document #{client_id}: #{e.message}"
      render_oauth_error('invalid_client', e.message)
    end

    def check_requested_resource
      Array(params[:resource]).each do |resource|
        host = URI.parse(resource.to_s).host
        next if host.present? && host.casecmp?(URI.parse(OauthMetadataController.base_url(request)).host)

        return render_oauth_error('invalid_target', "Tokens can only be issued for #{OauthMetadataController.mcp_url(request)}")
      rescue URI::InvalidURIError
        return render_oauth_error('invalid_target', 'resource must be a URL')
      end
    end

    def render_oauth_error(code, description)
      render json: { error: code, error_description: description }, status: :bad_request
    end
  end
end
