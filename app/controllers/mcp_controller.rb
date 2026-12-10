# Serves the Notebook.ai MCP server (NotebookMcp) over Streamable HTTP at /mcp, so AI assistants
# like Claude and ChatGPT can read and edit the signed-in user's pages and documents.
#
# Each request is self-contained (stateless mode) and carries a bearer token: either an OAuth
# access token from a connected app (Claude, ChatGPT; see config/initializers/doorkeeper.rb), or a
# personal access token from Settings > API tokens. Without one, the 401 points clients at
# /.well-known/oauth-protected-resource so they can start the OAuth sign-in.
class McpController < ActionController::API
  before_action :authenticate_token!
  before_action :track_usage!
  after_action  :log_api_request

  def handle
    server    = NotebookMcp.server(@credential)
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(
      server,
      stateless:                  true,
      serve_subscriptions_listen: false,
      allowed_hosts:              self.class.allowed_hosts,
      # Every request carries a bearer token, which browsers never attach on their own
      allowed_origins:            :any
    )

    status, headers, body = transport.handle_request(request)
    content_type = headers.delete('Content-Type') || headers.delete('content-type') || 'application/json'
    headers.each { |name, value| response.headers[name] = value }

    chunks = []
    body.each { |chunk| chunks << chunk }
    body.close if body.respond_to?(:close)

    render body: chunks.join, status: status, content_type: content_type
  end

  # Host names the MCP server answers on, for the SDK's DNS rebinding check. Railway sets
  # RAILWAY_PUBLIC_DOMAIN for PR preview environments; MCP_ALLOWED_HOSTS adds any others.
  def self.allowed_hosts
    hosts = %w[notebook.ai www.notebook.ai]
    hosts << ENV['RAILWAY_PUBLIC_DOMAIN'] if ENV['RAILWAY_PUBLIC_DOMAIN'].present?
    hosts += ENV['MCP_ALLOWED_HOSTS'].to_s.split(',').map(&:strip)
    hosts << 'www.example.com' if Rails.env.test?
    hosts.reject(&:blank?)
  end

  private

  def authenticate_token!
    token       = request.authorization.to_s[/\ABearer\s+(\S+)\z/i, 1]
    @credential = ApiCredential.authenticate(token) if token
    return if @credential

    challenge = %(Bearer realm="Notebook.ai", resource_metadata="#{OauthMetadataController.protected_resource_metadata_url(request)}", scope="read write")
    challenge += ', error="invalid_token"' if token
    response.headers['WWW-Authenticate'] = challenge

    render json: {
      error: 'Sign in to Notebook.ai to connect, or send a token from Settings > API tokens as `Authorization: Bearer <token>`.'
    }, status: :unauthorized
  end

  def track_usage!
    @credential.track_request!
  rescue ApiUsageDay::LimitReached => e
    response.headers['Retry-After'] = e.retry_after.to_s
    render json: self.class.json_rpc_error(e.message, request_id), status: :too_many_requests
  end

  # A JSON-RPC error body, so MCP clients show the message instead of a bare HTTP status
  def self.json_rpc_error(message, id = nil)
    { jsonrpc: '2.0', id: id, error: { code: -32000, message: message } }
  end

  def request_id
    JSON.parse(request.raw_post)['id'] rescue nil
  end

  def log_api_request
    return unless @credential&.api_key

    ApiRequest.create!(api_key: @credential.api_key, result: response.status < 400 ? :success : :error, ip_address: request.remote_ip)
  end
end
