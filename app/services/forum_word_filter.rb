# Holds forum posts that use words from config/forum_word_filter.yml for moderation, so they're
# looked at before anyone sees them (see Extensions::Thredded::Post). Applies to the website and
# the app alike.
class ForumWordFilter
  CONFIG_PATH = Rails.root.join('config', 'forum_word_filter.yml')

  def self.phrases
    @phrases ||= Array(YAML.safe_load(File.read(CONFIG_PATH))['phrases']).map { |p| p.to_s.strip.downcase }.reject(&:blank?)
  end

  def self.pattern
    @pattern ||= begin
      parts = phrases.map do |phrase|
        if phrase.end_with?('*')
          "#{Regexp.escape(phrase.chomp('*')).gsub('\\ ', '\s+')}\\w*"
        else
          Regexp.escape(phrase).gsub('\\ ', '\s+')
        end
      end
      parts.any? ? /(?<![[:alnum:]])(?:#{parts.join('|')})(?![[:alnum:]])/i : nil
    end
  end

  # Whether any of the texts uses a filtered word
  def self.match?(*texts)
    return false if pattern.nil?

    texts.compact.any? { |text| pattern.match?(text.to_s) }
  end
end
