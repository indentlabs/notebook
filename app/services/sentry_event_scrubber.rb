# Applies the app's filter_parameters list (config/initializers/filter_parameter_logging.rb)
# to the request data Sentry collects. With send_default_pii on, Sentry sends
# the raw request body, query string, cookies and headers as they arrived, so
# without this the log filter list wouldn't apply there.
class SentryEventScrubber
  FILTERED = '[FILTERED]'.freeze

  # Headers whose whole value is a credential.
  FILTERED_HEADERS = %w(Authorization Proxy-Authorization Cookie Set-Cookie X-Api-Key).freeze

  class << self
    # config.before_send / config.before_send_transaction
    def scrub_event(event, _hint = nil)
      scrub_request(event.request) if event.respond_to?(:request) && event.request
      scrub_spans(event.spans) if event.respond_to?(:spans) && event.spans
      event
    end

    # config.before_breadcrumb
    def scrub_breadcrumb(breadcrumb, _hint = nil)
      breadcrumb.data = scrub_hash_with_urls(breadcrumb.data) if breadcrumb.data.is_a?(Hash)
      breadcrumb
    end

    def filter_hash(hash)
      parameter_filter.filter(hash)
    end

    # "/path?token=abc&page=2" => "/path?token=[FILTERED]&page=2"
    def filter_url(url)
      return url unless url.is_a?(String) && url.include?('?')

      path, query = url.split('?', 2)
      "#{path}?#{filter_query_string(query)}"
    end

    def filter_query_string(query)
      return query if query.blank?

      query.split('&').map { |pair|
        key, value = pair.split('=', 2)
        next pair if value.nil?

        name = Rack::Utils.unescape(key.to_s)
        filtered = parameter_filter.filter(name => value)[name]
        filtered == FILTERED ? "#{key}=#{FILTERED}" : pair
      }.join('&')
    rescue ArgumentError
      FILTERED
    end

    private

    def parameter_filter
      ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    end

    def scrub_request(request)
      request.data         = filter_body(request.data) if request.data
      request.query_string = filter_query_string(request.query_string) if request.query_string
      request.url          = filter_url(request.url) if request.url
      request.cookies      = request.cookies.transform_values { FILTERED } if request.cookies.is_a?(Hash)
      if request.headers.is_a?(Hash)
        request.headers = request.headers.each_with_object({}) do |(name, value), headers|
          headers[name] = FILTERED_HEADERS.any? { |h| h.casecmp?(name.to_s) } ? FILTERED : value
        end
      end
    end

    # Form posts arrive as a hash; JSON and other bodies as a raw string.
    def filter_body(data)
      case data
      when Hash
        filter_hash(data)
      when String
        parsed = JSON.parse(data)
        parsed.is_a?(Hash) || parsed.is_a?(Array) ? filter_hash('_json' => parsed)['_json'].to_json : data
      else
        data
      end
    rescue JSON::ParserError
      # Not JSON (or cut off at Sentry's size limit): we can't tell what's in
      # it, so leave it out rather than risk sending a credential.
      FILTERED
    end

    def scrub_spans(spans)
      spans.each do |span|
        next unless span.is_a?(Hash)

        data_key = span.key?(:data) ? :data : 'data'
        span[data_key] = scrub_hash_with_urls(span[data_key]) if span[data_key].is_a?(Hash)
        %i(description).each do |key|
          span[key] = filter_url(span[key]) if span[key].is_a?(String)
        end
      end
    end

    # Filters keys like the logs do, and query strings inside path/url values.
    def scrub_hash_with_urls(hash)
      filtered = filter_hash(hash)
      filtered.each_with_object({}) do |(key, value), result|
        result[key] = case key.to_s
                      when 'path', 'url', 'http.url' then filter_url(value)
                      when 'query', 'http.query'      then filter_query_string(value)
                      else value
                      end
      end
    end
  end
end
