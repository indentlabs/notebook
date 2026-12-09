module TimeZonesHelper
  # A settings time zone name as it reads in a sentence: "Pacific Time (US & Canada)", "UTC", or "Tokyo time"
  def time_zone_label(name)
    name.include?('Time') || name == 'UTC' ? name : "#{name} time"
  end
end
