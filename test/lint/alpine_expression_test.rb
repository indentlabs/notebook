require 'test_helper'

# Alpine.js attributes (x-data, x-show, :class, @click, ...) and inline on*
# handlers hold JavaScript. ERB's HTML escaping doesn't keep a value inside a
# JavaScript string there, because the browser decodes the attribute before the
# expression runs. So text that people type (page names, category labels,
# tags, folder titles...) has to go in with js_string(value), or j(value)
# inside quotes, never as a bare '<%= value %>'.
#
# This test finds every <%= %> inside a quoted string in one of those
# attributes and fails unless it is escaped for JavaScript or is one of the
# values below that only ever come from our own code (class names, colors,
# ids, paths, enum values). If it flags a new line:
#
# - anything a user can set: write <%= js_string(value) %> without the quotes
# - a value only our code sets: add it to STATIC_EXPRESSIONS
class AlpineExpressionTest < ActiveSupport::TestCase
  ATTRIBUTE = /(?<![\w-])(?:x-[\w:.-]+|@[\w:.-]+|:[\w-]+|on[a-z]+)="([^"]*)"/m
  ERB_OUTPUT = /<%=(.*?)-?%>/m

  ESCAPED = /\A(?:j|escape_javascript|js_string)\b/
  # Route helpers percent-encode quotes, so their output is safe in a string
  ROUTE_HELPER = /_(?:path|url)\b/

  STATIC_PATTERNS = [
    /(?:\A|\.|_)id\z/,                    # record ids
    /color\b/,                            # theme colors and classes
    /\A[\w.]+\.downcase(?:\.pluralize)?\z/
  ].freeze

  STATIC_EXPRESSIONS = [
    "content_type.name", "Universe.name", "content_type.titleize",
    "content_type", "content_type_name.pluralize.downcase", "content_group[:type].downcase",
    "raw_content.class.name.downcase", "raw_content.class.name.downcase.pluralize",
    "item.page_type.downcase.pluralize", "reaction[:name].downcase",
    "event.event_type || 'general'", "book.status", "status", "style", "type_key",
    "entity_type", "panel_name", "icon", "id", "index", "i", "group[:date].to_s",
    "dropdown_var", "ring_color", "selected_bg", "selected_id || 'none'", "field_uuid",
    "view_mode_storage_key", "add_tag_action", "remove_tag_action", "suggestions_url",
    "content.count", "@content.count", "@total_content_count || 0"
  ].freeze

  # Values typed by users that once sat in Alpine attributes. The downcase
  # pattern above would otherwise wave them through.
  USER_TEXT = /(?:name|title|label|tag|description|notes|privacy|status|value)\b/

  test "user text in Alpine attributes and inline handlers is escaped for JavaScript" do
    offenders = []

    Dir[Rails.root.join('app/views/**/*.erb')].sort.each do |path|
      source = File.read(path)
      outputs = []
      masked = source.gsub(ERB_OUTPUT) { outputs << $1.strip; "\u0000#{outputs.size - 1}\u0000" }

      masked.scan(ATTRIBUTE) do
        value = Regexp.last_match(1)
        offset = Regexp.last_match.begin(1)

        value.scan(/\u0000(\d+)\u0000/) do
          position = Regexp.last_match.begin(0)
          before = value[0...position]
          next unless before.count("'").odd? || before.count('`').odd?

          expression = outputs[Regexp.last_match(1).to_i]
          next if expression.match?(ESCAPED) || expression.match?(ROUTE_HELPER)
          next if STATIC_EXPRESSIONS.include?(expression)
          next if !expression.match?(USER_TEXT) && STATIC_PATTERNS.any? { |p| expression.match?(p) }
          next if STATIC_EXPRESSIONS.include?(expression.sub(/\.downcase\z/, ''))

          line = masked[0...(offset + position)].count("\n") + 1
          offenders << "#{path.delete_prefix("#{Rails.root}/")}:#{line}: <%= #{expression} %>"
        end
      end
    end

    assert offenders.empty?, <<~MSG
      These values sit inside a JavaScript string in an Alpine attribute or
      inline handler. Use <%= js_string(value) %> (without the surrounding
      quotes) for anything a user can type, or add a code-only value to
      STATIC_EXPRESSIONS in #{__FILE__.delete_prefix("#{Rails.root}/")}:

      #{offenders.join("\n")}
    MSG
  end

  test "js_string keeps quotes, backslashes and tags inside the string" do
    helper = Object.new.extend(ApplicationHelper)
    label = %q{x')||alert(1)||('"\\</script>}
    literal = helper.js_string(label)

    assert_equal label, JSON.parse("[#{literal}]").first
    assert_no_match(/<|>/, literal)
    # ERB escapes the result, and the browser decodes it back to the same literal
    assert_equal literal, CGI.unescapeHTML(ERB::Util.html_escape(literal))
    assert_equal '""', helper.js_string(nil)
  end
end
