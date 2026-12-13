# Filters a list of pages down to those with any of the chosen tags, and
# lists the tags there are to choose from.
#
# Every tagged page has its own PageTag row, so a tag used on five pages is
# five rows. The filter menu should still list it once, so tags are told
# apart by slug.
#
#   filter = PageTagFilter.new(current_user.documents, page_type: 'Document', slugs: ['draft'])
#   filter.available_tags  # => one PageTag per distinct tag on those documents
#   filter.selected_tags   # => the 'draft' PageTag, if any document has it
#   filter.pages           # => the documents tagged 'draft'
#
# Pages can be a relation (filtered in SQL, and still chainable) or an array.
class PageTagFilter
  def initialize(pages, page_type:, slugs: [])
    @pages     = pages
    @page_type = page_type
    @slugs     = Array(slugs)
  end

  def active?
    @slugs.any?
  end

  def available_tags
    @available_tags ||= tags_on_pages.order(:tag).to_a.uniq(&:slug)
  end

  def selected_tags
    @selected_tags ||= available_tags.select { |tag| @slugs.include?(tag.slug) }
  end

  def pages
    return @pages unless active?

    tagged_page_ids = tags_on_pages.where(slug: @slugs).select(:page_id)

    if relation?
      @pages.where(id: tagged_page_ids)
    else
      tagged_page_ids = tagged_page_ids.pluck(:page_id).to_set
      @pages.select { |page| tagged_page_ids.include?(page.id) }
    end
  end

  private

  def tags_on_pages
    PageTag.where(page_type: @page_type, page_id: page_ids)
  end

  def page_ids
    relation? ? @pages.unscope(:select, :order).select(:id) : @pages.map(&:id)
  end

  def relation?
    @pages.is_a?(ActiveRecord::Relation)
  end
end
