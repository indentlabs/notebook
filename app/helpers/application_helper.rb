# Helps generate HTML constructs for object owned by the user
module ApplicationHelper
  # Writes a value as a JavaScript string literal for Alpine.js attributes
  # (x-show, x-data, :class, @click) and inline on* handlers. Always use this
  # instead of '<%= value %>' for anything a user can type: the browser decodes
  # HTML escaping before the expression runs, so only the JSON quoting keeps
  # the value a plain string. The result stays HTML-escaped by ERB.
  def js_string(value)
    value.to_s.to_json
  end

  # Shares outlive a page's privacy setting, so check before previewing one
  def share_preview_visible?(page)
    page&.readable_by?(current_user || User.new)
  end

  def content_class_from_name(class_name)
    # If we pass in a class (e.g. Character instead of "Character") by mistake, just return it
    return class_name if class_name.is_a?(Class)

    # Extra whitelisting for some other classes we don't necessarily want in the content_types array
    return Folder if class_name == Folder.name

    Rails.application.config.content_types_by_name[class_name]
  end

  # Will output a link to the item if it exists and is owned by the
  # current logged-in user. Otherwise will just print a text title
  def link_if_present(name, type)
    return name unless session[:user]
    result = find_by_name_and_type name, type.downcase, current_user.id

    result.nil? ? name : link_to(name, result)
  end

  def find_by_name_and_type(name, type, userid)
    model = type.titleize.constantize unless type.blank?
    model.where(name: name, user_id: userid).first unless model.nil?
  end

  def print_property(title, value, type = '')
    return unless value.present?

    [
      '<dt><strong>', title, ':</strong></dt>',
      '<dd>', simple_format(link_if_present(value, type)), '</dd>'
    ].join('').to_s.html_safe
  end

  def title(*parts)
    content_for(:title) { (parts << 'Notebook').join(' - ') } unless parts.empty?
  end

  def clean_links(html)
    return '' if html.nil?

    html.gsub!(/\<a href=["'](.*?)["']\>(.*?)\<\/a\>/mi, '<a href="\1" rel="nofollow">\2</a>')
    html.html_safe
  end

  # A document (or revision) body as it's shown to readers: cleaned down to the
  # markup the document editor produces (see DocumentHtmlSanitizer), links get
  # rel="nofollow", and [[page-id]] tokens in the text become page links.
  def formatted_document_body(body)
    html = DocumentHtmlSanitizer.sanitize_cached(clean_links(body.to_s.dup).to_str)
    ContentFormatterService.substitute_content_links(html.dup, current_user).html_safe
  end

  def show_notice?(id: nil)
    user_signed_in? && current_user.notice_dismissals.where(notice_id: id).none?
  end

  # Abbreviates large counts (e.g. 1190921 => "1.19M") so stat displays keep
  # a predictable width; counts under 10,000 keep their full delimited form.
  def compact_number(number)
    number = number.to_i
    return number_with_delimiter(number) if number < 10_000

    number_to_human(number,
                    format: '%n%u',
                    precision: 3,
                    significant: true,
                    round_mode: :down,
                    units: { thousand: 'K', million: 'M', billion: 'B', trillion: 'T' })
  end

  def unread_inbox_count
    return 0 unless user_signed_in?
    
    @unread_inbox_count ||= begin
      Thredded::PrivateTopic
        .for_user(current_user)
        .unread(current_user)
        .count
    rescue
      0
    end
  end

  # Models whose edit page isn't their own polymorphic edit route (e.g.
  # Timeline, Document, TimelineEvent) define #edit_path; everything else
  # uses the standard route. Returns nil when there's no record to link to.
  def edit_path_for(record)
    return nil if record.nil?

    record.respond_to?(:edit_path) ? record.edit_path : edit_polymorphic_path(record)
  end

  # Links a user-entered web address (like a profile website) as text. Only
  # http(s) addresses become links; anything else is shown as plain text.
  def external_link_to(url, **options)
    href = ExternalUrl.href_for(url)
    return content_tag(:span, url) if href.nil?

    link_to url, href, **options
  end
end
