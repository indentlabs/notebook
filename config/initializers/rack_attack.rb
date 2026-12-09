class Rack::Attack
  DOCUMENT_UNLOCK_PATH = %r{\A/documents/(\d+)/unlock/?\z}i

  # Production's cache lives in files on each server, so counters have to be kept somewhere shared
  Rack::Attack.cache.store = if Rails.env.production?
    ActiveSupport::Cache::RedisCacheStore.new(url: ENV.fetch('REDIS_URL', 'redis://localhost:6379/1'), namespace: 'rack_attack')
  else
    ActiveSupport::Cache::MemoryStore.new
  end

  # Normalized the way the router sees it, so that spellings like //documents/01/unlock
  # or /documents/%31/unlock count against the same document's limits.
  def self.document_unlock_id(req)
    return unless req.post?

    Rack::Utils.unescape_path(req.path).squeeze('/')[DOCUMENT_UNLOCK_PATH, 1]&.to_i
  end

  # Cloudflare is in front of the site, so req.ip is one of its addresses or a proxy's, not the reader's.
  # A request that skips Cloudflare could fake this header, but that only gets it around the per-visitor limit.
  def self.visitor_ip(req)
    req.get_header('HTTP_CF_CONNECTING_IP').presence || req.ip
  end

  # Guessing a document's password. These only match the unlock path, so nothing else touches Redis.
  throttle('document_unlock/ip', limit: 10, period: 1.minute) { |req| visitor_ip(req) if document_unlock_id(req) }
  throttle('document_unlock/document', limit: 30, period: 1.minute) { |req| document_unlock_id(req) }

  # Each attempt ties up a Puma thread for a slow bcrypt check, so this keeps a flood of them
  # spread across many documents from taking the site down.
  throttle('document_unlock/site', limit: 300, period: 1.minute) { |req| 'all' if document_unlock_id(req) }

  # Requests made with a personal access token (scripts, AI agents), counted per token.
  # Only requests that carry a bearer token match, so the site's own pages never touch Redis here.
  API_TOKEN_PERIOD = 5.minutes

  def self.api_token_key(req)
    return unless req.path.start_with?('/api/', '/mcp')

    token = req.get_header('HTTP_AUTHORIZATION').to_s[/\ABearer\s+(\S+)\z/i, 1]
    Digest::SHA256.hexdigest(token) if token
  end

  throttle('api/token', limit: 600, period: API_TOKEN_PERIOD) { |req| api_token_key(req) }

  # OAuth client registration and token requests, per visitor
  throttle('api/oauth_register', limit: 20, period: 1.hour) { |req| visitor_ip(req) if req.post? && req.path == '/oauth/register' }
  throttle('api/oauth_token', limit: 60, period: API_TOKEN_PERIOD) { |req| visitor_ip(req) if req.post? && req.path == '/oauth/token' }

  self.throttled_responder = lambda do |req|
    if req.env['rack.attack.matched'].to_s.start_with?('api/')
      body = { error: 'Too many requests. Slow down and try again shortly.', code: 'rate_limited' }.to_json
      [429, { 'Content-Type' => 'application/json', 'Retry-After' => API_TOKEN_PERIOD.to_i.to_s }, [body]]
    else
      # Back to the lock screen, which explains what happened
      [302, { 'Location' => "/documents/#{document_unlock_id(req)}?too_many_attempts=1" }, []]
    end
  end
end
