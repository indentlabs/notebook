# Tag filtering for index pages: narrows the page list to the tags chosen in
# the filter menu (see PageTagFilter and PageTagsHelper#selected_tag_slugs).
#
#   @documents = filter_by_page_tags(@documents, page_type: Document.name)
#
# Also sets what the menu shows: @page_tags (every tag on the pages, once
# each) and @filtered_page_tags (the chosen ones).
module FiltersByPageTags
  extend ActiveSupport::Concern

  private

  def filter_by_page_tags(pages, page_type:)
    filter = PageTagFilter.new(pages, page_type: page_type, slugs: helpers.selected_tag_slugs)

    @page_tags          = filter.available_tags
    @filtered_page_tags = filter.selected_tags

    filter.pages
  end
end
