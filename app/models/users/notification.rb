class Notification < ApplicationRecord
  belongs_to :user

  # Notification messages are short bits of markup built by the app: a few
  # inline tags plus colour classes. When showing one, keep only that.
  MESSAGE_TAGS = %w(div span p strong b em i u small br).freeze

  MATERIAL_COLORS = %w(
    red pink purple deep-purple indigo blue light-blue cyan teal green
    light-green lime yellow amber orange deep-orange brown grey blue-grey
  ).freeze

  MESSAGE_CLASS_PATTERN = /\A(?:
    (?:text|bg)-[a-z]+(?:-\d{2,3})? |
    text-(?:lighten|darken|accent)-\d |
    (?:#{MATERIAL_COLORS.join('|')})(?:-text)? |
    px-1 | rounded
  )\z/x.freeze

  class MessageScrubber < Rails::Html::PermitScrubber
    REMOVE_WITH_CONTENTS = %w(script style template noscript textarea select iframe object embed svg math).freeze

    def initialize
      super
      self.tags = MESSAGE_TAGS
      self.attributes = %w(class)
    end

    def scrub_node(node)
      if REMOVE_WITH_CONTENTS.include?(node.name)
        node.remove
        return Loofah::Scrubber::STOP
      end

      super
    end

    def scrub_attributes(node)
      super

      if node['class']
        kept = node['class'].split.grep(MESSAGE_CLASS_PATTERN)
        kept.any? ? node['class'] = kept.join(' ') : node.remove_attribute('class')
      end
    end
  end

  # The message as it's shown in the notification menu and list.
  def display_message_html
    return ''.html_safe if message_html.blank?

    Rails::Html::SafeListSanitizer.new.sanitize(message_html, scrubber: MessageScrubber.new).to_s.html_safe
  end
end
