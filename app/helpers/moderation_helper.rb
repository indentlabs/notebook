module ModerationHelper
  TRIGGER_HIGHLIGHT_CLASSES = 'bg-red-200 dark:bg-red-800 text-red-900 dark:text-red-100 px-0.5 rounded'.freeze

  # The post's text, escaped, with each trigger word wrapped in a <mark>.
  def highlight_moderation_triggers(content, triggers)
    content = content.to_s
    triggers = Array(triggers).map(&:to_s).reject(&:empty?).uniq
    return content if triggers.empty?

    pattern = Regexp.union(triggers.sort_by { |t| -t.length })
    parts = content.split(/(#{pattern})/)
    safe_join(parts.map do |part|
      triggers.include?(part) ? content_tag(:mark, part, class: TRIGGER_HIGHLIGHT_CLASSES) : part
    end)
  end
end
