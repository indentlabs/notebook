require 'test_helper'

# Alpine.js attributes (x-data, x-show, :class, @click, ...) and inline on*
# handlers are JavaScript. Escaping doesn't make text safe to put in them: the
# browser decodes the attribute before the expression runs, and a mistake in
# the escaping turns someone's page name into code.
#
# So text that people type (page names, category labels, tags, titles, field
# values, privacy settings, URL params...) never goes inside these attributes.
# Put it in a data attribute, where normal HTML escaping is enough, and read it
# from the expression:
#
#   <button data-tag="<%= tag %>" @click="addTag($el.dataset.tag)">
#   <div data-tags="<%= tags.to_json %>" x-data="{ tags: JSON.parse($el.dataset.tags) }">
#
# or refer to the record by id (showCategory(<%= category[:id] %>)).
#
# This test reads every <%= %> inside one of these attributes and fails unless
# it's one of the code-only values below: ids, booleans, colors, routes, counts
# and names that come from our own code. If it flags a value only our code
# sets, add it to CODE_ONLY_EXPRESSIONS.
class AlpineExpressionTest < ActiveSupport::TestCase
  ATTRIBUTE  = /(?<![\w-])(?:x-[\w:.-]+|@[\w:.-]+|:[\w-]+|on[a-z]+)="([^"]*)"/m
  ERB_OUTPUT = /<%=(.*?)-?%>/m

  CODE_ONLY_PATTERNS = [
    /(?:\A|[.\[:_])id\]?\z/,              # record ids
    /\?\z/, /\? 'true' : 'false'\z/,      # booleans
    / == '\w+'\z/, /\.include\?\([\w.]+\)\z/,
    /color\]?\z/,                         # theme colors and classes
    /_(?:path|url)\b/,                    # route helpers percent-encode their output
    /\.count\z/
  ].freeze

  CODE_ONLY_EXPRESSIONS = [
    # page types and other names defined in code
    "content_type", "content_type.name", "content_type.downcase", "content_type.titleize",
    "j(content_type)", "content_type_name.pluralize.downcase", "content_group[:type].downcase",
    "Universe.name", "raw_content.class.name.downcase", "raw_content.class.name.downcase.pluralize",
    "item.page_type.downcase.pluralize", "linkable_types.map(&:name).to_json",
    "reaction[:name].downcase", "book.status", "status", "style", "type_key", "entity_type",
    "panel_name", "icon", "suggested_tag", "group[:date].to_s",
    "lang", "key", # tab keys hard-coded in main/developers and main/for_ai_assistants
    # values set by the partial's caller
    "dropdown_var", "ring_color", "selected_bg", "selected_id || 'none'", "field_uuid",
    "view_mode_storage_key", "add_tag_action", "remove_tag_action", "suggestions_url",
    "is_first_category", "is_desktop ? 'isDesktop' : '!isDesktop'",
    "user_signed_in? ? 'window.innerWidth >= 768' : 'false'",
    # numbers
    "i", "index", "index < 20", "@total_content_count || 0", "entity_list.count <= 4 ? 'true' : 'false'",
    "@document_books.count == 1 ? @document_books.first.id : 'null'",
    "content.data[:categories].first&.dig(:id).to_json",
    "@book.universe.present? && @book.universe.privacy == 'public'", "@navbar_color.presence || '#2196F3'",
    # Year in Review charts (data/_review_trend): month counts and ReviewCharts'
    # arrays of integers, plus Ruby's month names
    "charts.months - 1", "length", "values.to_json", "Date::MONTHNAMES.compact.to_json"
  ].freeze

  test "Alpine attributes and inline handlers only contain values from our own code" do
    offenders = []

    Dir[Rails.root.join('app/views/**/*.erb')].sort.each do |path|
      outputs = []
      masked = File.read(path).gsub(ERB_OUTPUT) { outputs << $1.strip; "\u0000#{outputs.size - 1}\u0000" }

      masked.scan(ATTRIBUTE) do
        offset = Regexp.last_match.begin(1)

        Regexp.last_match(1).scan(/\u0000(\d+)\u0000/) do
          expression = outputs[Regexp.last_match(1).to_i]
          next if CODE_ONLY_EXPRESSIONS.include?(expression)
          next if CODE_ONLY_PATTERNS.any? { |pattern| expression.match?(pattern) }

          line = masked[0...(offset + Regexp.last_match.begin(0))].count("\n") + 1
          offenders << "#{path.delete_prefix("#{Rails.root}/")}:#{line}: <%= #{expression} %>"
        end
      end
    end

    assert offenders.empty?, <<~MSG
      These values are written straight into an Alpine attribute or inline
      handler. Move anything a user can type into a data attribute and read it
      with $el.dataset (or this.dataset in on* handlers), or refer to the record
      by id. If the value only ever comes from our own code, add it to
      CODE_ONLY_EXPRESSIONS in #{__FILE__.delete_prefix("#{Rails.root}/")}.

      #{offenders.join("\n")}
    MSG
  end
end
