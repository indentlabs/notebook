# Serves the Notebook.ai MCP server (NotebookMcp) over Streamable HTTP at /mcp, so AI assistants
# like Claude and ChatGPT can read and edit the signed-in user's pages and documents.
#
# Each request is self-contained (stateless mode) and authenticated with a personal access
# token from Settings > API tokens, sent as `Authorization: Bearer nbk_...`.
class McpController < ActionController::API
  before_action :authenticate_token!
  after_action  :log_api_request

  def handle
    server    = NotebookMcp.server(user: @api_key.user, api_key: @api_key)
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
    token    = request.authorization.to_s[/\ABearer\s+(\S+)\z/i, 1]
    @api_key = ApiKey.authenticate(token) if token

    return if @api_key

    response.headers['WWW-Authenticate'] = 'Bearer realm="Notebook.ai", error="invalid_token"'
    render json: {
      error: 'Connect with a Notebook.ai API token: create one under Settings > API tokens and send it as `Authorization: Bearer <token>`.'
    }, status: :unauthorized
  end

  def log_api_request
    return unless @api_key

    ApiRequest.create!(api_key: @api_key, result: response.status < 400 ? :success : :error, ip_address: request.remote_ip)
  end
end
