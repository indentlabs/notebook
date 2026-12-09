# Turns a browser's time zone (an IANA identifier, from Intl.DateTimeFormat().resolvedOptions().timeZone,
# like "America/Toronto") into one of the time zones users can pick in their settings
# (ActiveSupport::TimeZone names, like "Eastern Time (US & Canada)").
#
# Only about 150 IANA zones have a named Rails equivalent, so a zone without one gets a Rails zone
# whose clocks agree with it all year (the same offset in January and July, so the same daylight
# saving rules), preferring one in the same region. Days then start and end at the same moments,
# which is what writing days need.
module TimeZoneResolver
  # Browsers still report some zones by their old names (Chrome says "Asia/Calcutta"), and a
  # server's time zone data may only have one of the two names
  RENAMED = {
    'Asia/Calcutta' => 'Asia/Kolkata', 'Asia/Saigon' => 'Asia/Ho_Chi_Minh', 'Asia/Katmandu' => 'Asia/Kathmandu',
    'Asia/Rangoon' => 'Asia/Yangon', 'Asia/Dacca' => 'Asia/Dhaka', 'Asia/Ulan_Bator' => 'Asia/Ulaanbaatar',
    'Asia/Thimbu' => 'Asia/Thimphu', 'Asia/Macao' => 'Asia/Macau', 'Europe/Kiev' => 'Europe/Kyiv',
    'America/Buenos_Aires' => 'America/Argentina/Buenos_Aires', 'America/Godthab' => 'America/Nuuk',
    'Atlantic/Faeroe' => 'Atlantic/Faroe', 'Pacific/Truk' => 'Pacific/Chuuk', 'Pacific/Ponape' => 'Pacific/Pohnpei'
  }.freeze
  UTC_NAMES = %w[UTC Etc/UTC Etc/UCT UCT Etc/GMT GMT Etc/GMT0 GMT0 Etc/Universal Universal Etc/Zulu Zulu].freeze

  # @return [String, nil] a Rails time zone name, or nil for something that isn't a time zone
  def self.rails_name_for(iana)
    iana = iana.to_s
    return nil if iana.empty?
    return 'UTC' if UTC_NAMES.include?(iana)

    tz = load(iana)
    return nil if tz.nil?

    names = [iana, tz.identifier, tz.canonical_identifier, RENAMED[iana], RENAMED.key(iana)].compact.uniq
    zones = ActiveSupport::TimeZone.all.select(&:tzinfo)

    candidates = zones.select { |zone| names.include?(zone.tzinfo.identifier) || names.include?(zone.tzinfo.canonical_identifier) }
    if candidates.empty?
      candidates = zones.select { |zone| same_offsets?(zone.tzinfo, tz) }
      region = "#{iana.split('/').first}/"
      in_region = candidates.select { |zone| zone.tzinfo.identifier.start_with?(region) }
      candidates = in_region if in_region.any?
    end

    # Several Rails zones can share an IANA zone (Edinburgh and London); prefer the one named after the city
    cities = [iana, RENAMED[iana]].compact.map { |name| name.split('/').last.tr('_', ' ') }
    (candidates.find { |zone| cities.include?(zone.name) } || candidates.first)&.name
  end

  # The IANA identifier for a Rails time zone name, for comparing with a browser's zone
  def self.iana_for(rails_name)
    ActiveSupport::TimeZone[rails_name.to_s]&.tzinfo&.identifier
  end

  def self.load(iana)
    TZInfo::Timezone.get(iana)
  rescue TZInfo::InvalidTimezoneIdentifier
    other_name = RENAMED[iana] || RENAMED.key(iana)
    other_name && load(other_name)
  end
  private_class_method :load

  def self.same_offsets?(a, b)
    year = Time.now.utc.year
    [Time.utc(year, 1, 15), Time.utc(year, 7, 15)].all? do |moment|
      a.period_for_utc(moment).utc_total_offset == b.period_for_utc(moment).utc_total_offset
    end
  end
  private_class_method :same_offsets?
end
