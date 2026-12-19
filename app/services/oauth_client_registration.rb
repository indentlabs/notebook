# Lets MCP clients register with Notebook.ai's OAuth server without anyone creating an app by hand:
#
# - Dynamic Client Registration (RFC 7591): the client POSTs its details to /oauth/register.
# - Client ID Metadata Documents: the client's id is an https URL serving its details as JSON,
#   which we fetch the first time we see it (and again after a day).
#
# Both create public clients (no secret) unless a DCR client asks for client_secret_* auth.
class OauthClientRegistration
  class Invalid < StandardError; end

  LOOPBACK_HOSTS        = %w[localhost 127.0.0.1 ::1 [::1]].freeze
  METADATA_TTL          = 1.day
  METADATA_MAX_BYTES    = 64.kilobytes
  METADATA_TIMEOUT      = 5 # seconds; Claude allows 10 for the whole authorization request
  MAX_REDIRECT_URIS     = 10

  # RFC 7591 registration. Returns the response body for the client.
  def self.register!(params)
    redirect_uris = validate_redirect_uris!(params[:redirect_uris])
    auth_method   = params[:token_endpoint_auth_method].presence || 'client_secret_basic'
    unless %w[none client_secret_basic client_secret_post].include?(auth_method)
      raise Invalid, "token_endpoint_auth_method #{auth_method} isn't supported"
    end

    grant_types = Array(params[:grant_types].presence || %w[authorization_code])
    unless (grant_types - %w[authorization_code refresh_token]).empty?
      raise Invalid, 'Only the authorization_code and refresh_token grant types are supported'
    end

    application = Doorkeeper::Application.create!(
      name:              client_name(params[:client_name], redirect_uris),
      redirect_uri:      redirect_uris.join("\n"),
      scopes:            OauthMetadataController::SCOPES.join(' '),
      confidential:      auth_method != 'none',
      registration_type: 'dynamic',
      client_uri:        safe_https_url(params[:client_uri])
    )

    {
      client_id:                  application.uid,
      client_secret:              (application.plaintext_secret if application.confidential?),
      client_id_issued_at:        application.created_at.to_i,
      client_secret_expires_at:   (0 if application.confidential?),
      client_name:                application.name,
      redirect_uris:              redirect_uris,
      token_endpoint_auth_method: auth_method,
      grant_types:                %w[authorization_code refresh_token],
      response_types:             ['code'],
      scope:                      application.scopes.to_s
    }.compact
  end

  def self.metadata_document_url?(client_id)
    uri = URI.parse(client_id.to_s)
    uri.is_a?(URI::HTTPS) && uri.path.present? && uri.path != '/' && uri.fragment.nil? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    false
  end

  # The application for a Client ID Metadata Document URL, fetching or refreshing it as needed.
  def self.application_for_metadata_document!(client_id)
    application = Doorkeeper::Application.find_by(uid: client_id)
    raise Invalid, 'That client_id belongs to a registered app' if application && application.registration_type != 'metadata_document'
    return application if application && application.metadata_fetched_at&.after?(METADATA_TTL.ago)

    metadata = fetch_metadata_document!(client_id)
    raise Invalid, 'The client metadata document has a different client_id' unless metadata['client_id'] == client_id

    if metadata['token_endpoint_auth_method'].present? && metadata['token_endpoint_auth_method'] != 'none'
      raise Invalid, 'Only public clients (token_endpoint_auth_method "none") can use a client metadata document'
    end

    redirect_uris = validate_redirect_uris!(metadata['redirect_uris'])
    application ||= Doorkeeper::Application.new(uid: client_id, registration_type: 'metadata_document')
    application.assign_attributes(
      name:                client_name(metadata['client_name'], redirect_uris),
      redirect_uri:        redirect_uris.join("\n"),
      scopes:              OauthMetadataController::SCOPES.join(' '),
      confidential:        false,
      client_uri:          safe_https_url(metadata['client_uri']),
      metadata_fetched_at: Time.current
    )
    application.save!
    application
  end

  def self.validate_redirect_uris!(uris)
    uris = Array(uris).map(&:to_s).map(&:strip).reject(&:blank?).uniq
    raise Invalid, 'redirect_uris is required' if uris.empty?
    raise Invalid, "At most #{MAX_REDIRECT_URIS} redirect_uris" if uris.size > MAX_REDIRECT_URIS

    uris.each do |uri|
      parsed = URI.parse(uri)
      ok = parsed.fragment.nil? && parsed.host.present? &&
           (parsed.scheme == 'https' || (parsed.scheme == 'http' && LOOPBACK_HOSTS.include?(parsed.host)))
      raise Invalid, "redirect_uri #{uri} must be https, or http on localhost" unless ok
    rescue URI::InvalidURIError
      raise Invalid, "redirect_uri #{uri} isn't a valid URL"
    end
    uris
  end

  def self.client_name(name, redirect_uris)
    name.to_s.strip.truncate(100).presence || URI.parse(redirect_uris.first).host
  end

  def self.safe_https_url(url)
    url = url.to_s.strip
    URI.parse(url).is_a?(URI::HTTPS) ? url.truncate(500) : nil
  rescue URI::InvalidURIError
    nil
  end

  # Fetches a metadata document without following redirects, and only from public addresses,
  # so a client_id can't make us request something on our own network.
  def self.fetch_metadata_document!(url)
    uri = URI.parse(url)
    address = Resolv.getaddresses(uri.host).map { |a| IPAddr.new(a) }.find { |ip| public_address?(ip) }
    raise Invalid, "Couldn't reach the client metadata document at #{url}" unless address

    http = Net::HTTP.new(uri.host, uri.port)
    http.ipaddr       = address.to_s
    http.use_ssl      = true
    http.open_timeout = METADATA_TIMEOUT
    http.read_timeout = METADATA_TIMEOUT

    body = +''
    http.request_get(uri.request_uri, 'Accept' => 'application/json') do |response|
      raise Invalid, "The client metadata document at #{url} returned HTTP #{response.code}" unless response.is_a?(Net::HTTPOK)

      response.read_body do |chunk|
        body << chunk
        raise Invalid, 'The client metadata document is too large' if body.bytesize > METADATA_MAX_BYTES
      end
    end

    JSON.parse(body).tap { |json| raise Invalid, 'The client metadata document must be a JSON object' unless json.is_a?(Hash) }
  rescue JSON::ParserError
    raise Invalid, "The client metadata document at #{url} isn't valid JSON"
  rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError, Resolv::ResolvError => e
    raise Invalid, "Couldn't fetch the client metadata document at #{url} (#{e.class.name})"
  end

  def self.public_address?(ip)
    !(ip.private? || ip.loopback? || ip.link_local? || ip.to_s == '0.0.0.0' || ip.to_s == '::' ||
      (ip.ipv4? && IPAddr.new('100.64.0.0/10').include?(ip)) || (ip.ipv6? && ip.ipv4_mapped?))
  end
end
