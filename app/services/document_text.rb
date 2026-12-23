# Converts between the document editor's HTML and plain text, for AI assistants and the API.
# Plain text uses blank lines between paragraphs and "#", "##", "###" for headings.
module DocumentText
  module_function

  BLOCK_TAGS = %w[p div h1 h2 h3 h4 h5 h6 li blockquote pre tr].freeze

  def to_text(html)
    return '' if html.blank?

    fragment = Nokogiri::HTML::DocumentFragment.parse(html)
    fragment.css('br').each { |br| br.replace("\n") }
    fragment.css('h1, h2, h3').each do |heading|
      heading.prepend_child('#' * heading.name[1].to_i + ' ')
    end
    fragment.css('li').each { |li| li.prepend_child('- ') }
    fragment.css(BLOCK_TAGS.join(', ')).each { |block| block.add_next_sibling("\n\n") }

    fragment.text.gsub(/ /, ' ').gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip
  end

  def to_html(text)
    text.to_s.gsub("\r\n", "\n").split(/\n{2,}/).map(&:strip).reject(&:empty?).map { |block|
      if (match = block.match(/\A(\#{1,3})\s+(.*)\z/m))
        level = match[1].length
        "<h#{level}>#{ERB::Util.html_escape(match[2].strip)}</h#{level}>"
      else
        "<p>#{ERB::Util.html_escape(block).gsub("\n", '<br>')}</p>"
      end
    }.join
  end
end
