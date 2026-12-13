# Cleans the HTML of a document body down to the markup the document editor
# (Medium Editor) produces, plus the common formatting that comes along when
# people paste in text from elsewhere. Everything else is dropped: tags that
# aren't listed keep their text but lose the tag, and attributes that aren't
# listed are removed. Links and image sources are limited to safe protocols
# and inline styles are limited to safe CSS properties by the underlying
# rails-html-sanitizer / Loofah scrubbers.
#
# Used both when a document is saved and when it's rendered, so documents
# saved before this existed are cleaned on display too.
class DocumentHtmlSanitizer
  TAGS = %w(
    p div span br hr
    b strong i em u s strike del ins sub sup small mark q cite abbr font
    h1 h2 h3 h4 h5 h6
    ul ol li dl dt dd
    blockquote pre code
    a img
    table thead tbody tfoot tr th td caption colgroup col
  ).freeze

  ATTRIBUTES = %w(
    href target rel title
    src alt width height
    style class align dir
    colspan rowspan span
    color face size
  ).freeze

  # Classes the app itself puts into rendered bodies (page links and their
  # colours). Anything else is dropped, so a body can't borrow the site's own
  # layout classes.
  CLASS_PATTERN = /\A(?:
    content_link | inline-link | chip | disabled | material-icons | left |
    [a-z]+(?:-[a-z]+)*-link |
    [a-z]+(?:-[a-z]+)*-text |
    text-(?:lighten|darken)-\d |
    text-[a-z]+-\d{2,3}
  )\z/x.freeze

  # Unlisted tags normally keep their contents; these lose them too, since
  # their contents are code or form fields rather than prose.
  REMOVE_WITH_CONTENTS = %w(script style template noscript textarea select option iframe object embed svg math).freeze

  # Bump when the allowlists change, so cached results are recomputed.
  CACHE_VERSION = 1

  class Scrubber < Rails::Html::PermitScrubber
    def initialize
      super
      self.tags = TAGS
      self.attributes = ATTRIBUTES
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

      # [[page-id]] tokens become page-link markup when a body is rendered, which
      # only belongs in text, so break up any left in attribute values.
      node.attribute_nodes.each do |attribute|
        attribute.value = attribute.value.gsub('[[', '[ [') if attribute.value.include?('[[')
      end

      if node['class']
        kept = node['class'].split.grep(CLASS_PATTERN)
        kept.any? ? node['class'] = kept.join(' ') : node.remove_attribute('class')
      end

      if node['target']
        if node.name == 'a' && node['target'] == '_blank'
          rel = node['rel'].to_s.split
          node['rel'] = (rel | %w(noopener)).join(' ')
        else
          node.remove_attribute('target')
        end
      end
    end
  end

  def self.sanitize(html)
    return '' if html.blank?

    Rails::Html::SafeListSanitizer.new.sanitize(html.to_str, scrubber: Scrubber.new).to_s
  end

  # Cleaning a long document takes a while (about a second for 100k words), so
  # cache the result for each distinct body for reading pages.
  def self.sanitize_cached(html)
    return '' if html.blank?

    key = ['document_html_sanitizer', CACHE_VERSION, Digest::SHA256.hexdigest(html.to_str)]
    Rails.cache.fetch(key, expires_in: 1.week) { sanitize(html) }
  end
end
