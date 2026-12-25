# OAuth discovery documents that MCP clients (Claude, ChatGPT, ...) read to find out how to
# sign a user in before calling /mcp:
#
#   /.well-known/oauth-protected-resource   RFC 9728: "this MCP server trusts this authorization server"
#   /.well-known/oauth-authorization-server RFC 8414: endpoints, PKCE, registration methods
#
# URLs are built from the host the client used, so www.notebook.ai and PR preview hosts each
# describe themselves.
class OauthMetadataController < ActionController::API
  SCOPES = %w[read write].freeze

  def self.base_url(request)
    ENV['OAUTH_ISSUER'].presence || request.base_url
  end

  def self.mcp_url(request)
    "#{base_url(request)}/mcp"
  end

  def self.protected_resource_metadata_url(request)
    "#{base_url(request)}/.well-known/oauth-protected-resource"
  end

  def protected_resource
    render json: {
      resource:                 self.class.mcp_url(request),
      authorization_servers:    [self.class.base_url(request)],
      scopes_supported:         SCOPES,
      bearer_methods_supported: ['header'],
      resource_name:            'Notebook.ai',
      resource_documentation:   "#{self.class.base_url(request)}/settings/api-tokens"
    }
  end

  def authorization_server
    base = self.class.base_url(request)

    render json: {
      issuer:                                base,
      authorization_endpoint:                "#{base}/oauth/authorize",
      token_endpoint:                        "#{base}/oauth/token",
      revocation_endpoint:                   "#{base}/oauth/revoke",
      registration_endpoint:                 "#{base}/oauth/register",
      scopes_supported:                      SCOPES,
      response_types_supported:              ['code'],
      response_modes_supported:              ['query'],
      grant_types_supported:                 %w[authorization_code refresh_token],
      code_challenge_methods_supported:      ['S256'],
      token_endpoint_auth_methods_supported: %w[none client_secret_basic client_secret_post],
      client_id_metadata_document_supported: true
    }
  end
end
