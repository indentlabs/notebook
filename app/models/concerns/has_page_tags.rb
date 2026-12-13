require 'active_support/concern'

module HasPageTags
  extend ActiveSupport::Concern

  included do
    has_many :page_tags, as: :page, dependent: :destroy
  end

  # Makes this page's tags exactly the given ones, adding and removing tags as
  # needed. Takes an array of tag names, or the single string tag fields
  # submit (names joined with PageTag::SUBMISSION_DELIMITER).
  def update_tags(tags)
    tags = tags.split(PageTag::SUBMISSION_DELIMITER) if tags.is_a?(String)
    tags = Array(tags).map(&:to_s).compact_blank.uniq
    current_tags = page_tags.pluck(:tag)

    (tags - current_tags).each do |tag|
      page_tags.find_or_create_by(tag: tag, slug: PageTagService.slug_for(tag), user: user)
    end

    page_tags.where(tag: current_tags - tags).destroy_all
  end
end
