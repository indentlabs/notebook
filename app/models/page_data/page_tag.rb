class PageTag < ApplicationRecord
  belongs_to :page, polymorphic: true
  belongs_to :user

  after_update :update_slug_to_reflect_label_changes

  # Documents, timelines and timeline events sync their tags as part of the row
  # (docs/mobile_sync.md), so a tag change is a change to the row
  SYNCED_WITH_PAGE = %w[Document Timeline TimelineEvent].freeze
  after_commit :bump_page_sync_version, if: -> { SYNCED_WITH_PAGE.include?(page_type) }

  def bump_page_sync_version
    page_type.constantize.unscoped.find_by(id: page_id)&.bump_sync_version_without_callbacks
  end

  # Delimiter to be used wherever we want to allow submitting multiple tags in a single string
  SUBMISSION_DELIMITER = ',,,|||,,,'

  def to_s
    self.tag
  end

  def self.icon
    'label'
  end

  def update_slug_to_reflect_label_changes
    self.update_slug! if (saved_change_to_tag? && self.tag.present?)
  end

  def update_slug!
    new_slug = PageTagService.slug_for(self.tag)
    self.update(slug: new_slug) unless new_slug == self.slug
  end
end
