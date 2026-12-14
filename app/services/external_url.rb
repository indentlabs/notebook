# Cleans up and checks web addresses that users type in (like the website
# on their profile) before we save them or turn them into links.
#
# Only absolute http and https addresses with a host are accepted. Anything
# else (other schemes, relative paths, unparseable input) is rejected.
module ExternalUrl
  ALLOWED_SCHEMES = %w(http https).freeze

  # Something that starts like "name:" where name has no dots. This catches
  # schemes such as "mailto:" or "ftp:" without mistaking "example.com:8080"
  # or "localhost:3000" for a scheme.
  SCHEME_PREFIX = /\A[a-z][a-z0-9+\-]*:(?!\d)/i

  # Returns a cleaned-up version of a user-entered address, for saving.
  # A bare "example.com" becomes "https://example.com". Values that don't
  # look like a web address are returned stripped but otherwise unchanged,
  # so validation can reject them.
  def self.normalize(value)
    return value if value.nil?

    url = value.to_s.strip
    return url if url.empty?
    return url if url.match?(%r{\Ahttps?://}i)
    return url if url.match?(SCHEME_PREFIX)
    return url if url.start_with?('/', '\\', '.', '#', '?')

    "https://#{url}"
  end

  # The address to put in an href, or nil when it isn't a safe web address.
  def self.href_for(value)
    return nil if value.blank?

    url = value.to_s.strip
    # Browsers drop tabs and newlines inside URLs, and there's no reason for
    # a real address to contain control characters or spaces.
    return nil if url.match?(/[[:cntrl:][:space:]]/)

    uri = URI.parse(url)
    return nil unless uri.is_a?(URI::HTTP) # URI::HTTPS is a subclass
    return nil unless ALLOWED_SCHEMES.include?(uri.scheme.to_s.downcase)
    return nil if uri.host.blank?

    url
  rescue URI::Error
    nil
  end

  def self.valid?(value)
    href_for(value).present?
  end
end
