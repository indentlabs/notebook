# One full-notebook zip export (see docs/notebook_export_format.md).
# A user keeps only their latest export; starting a new one removes the old.
class NotebookExport < ApplicationRecord
  STATUSES = %w(queued running ready failed).freeze
  # How long a finished zip stays downloadable.
  KEEP_FOR = 7.days

  belongs_to :user
  has_one_attached :archive, dependent: :purge_later

  validates :status, inclusion: { in: STATUSES }

  scope :recent_first, -> { order(created_at: :desc) }

  def in_progress?
    %w(queued running).include?(status)
  end

  def ready?
    status == 'ready' && archive.attached? && !expired?
  end

  def expired?
    finished_at.present? && finished_at < KEEP_FOR.ago
  end

  # A queued or running export that hasn't moved in a long time almost
  # certainly died with its worker; let the user start another.
  def stale?
    in_progress? && updated_at < 6.hours.ago
  end

  def filename
    "notebook-ai-export-#{(finished_at || created_at).to_date}.zip"
  end
end
