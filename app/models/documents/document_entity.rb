class DocumentEntity < ApplicationRecord
  belongs_to :entity, polymorphic: true, optional: true
  belongs_to :document_analysis, optional: true
  has_one :document, through: :document_analysis

  # Prevent linking the same entity multiple times to the same document
  validates :entity_id, uniqueness: { scope: [:document_analysis_id, :entity_type], message: "is already linked to this document" }, if: -> { entity_id.present? }

  after_create :match_notebook_page!, if: Proc.new { |de| de.entity_id.nil? }

  # Linked pages sync as part of the document (docs/mobile_sync.md)
  after_commit :bump_document_sync_version

  def bump_document_sync_version
    document_id = DocumentAnalysis.where(id: document_analysis_id).pick(:document_id)
    Document.unscoped.find_by(id: document_id)&.bump_sync_version_without_callbacks if document_id
  end

  # TODO should this be some chain of method aliases maybe? or cached on object?
  def document_owner
    document_analysis.document.user
  end

  def match_notebook_page!
    matched_entity = document_owner.send(entity_relation).detect do |entity|
      entity_match?(entity)
    end

    # If we found a Notebook.ai entity to match to, hurrah!
    if matched_entity.present?
      update(
        entity_type: matched_entity.class.name,
        entity_id:   matched_entity.id
      )
    end

    # Return true/false for whether we found a match
    matched_entity.present?
  end

  # Analyze this entity within the context of an existing document analysis
  # AKA this entity was probably added manuallly post-analysis
  def analyze!
    DocumentEntityAnalysisJob.perform_later(id)
  end

  def entity_relation
    # 'Character' => 'characters'
    self.entity_type.downcase.pluralize
  end

  def entity_match?(entity)
    return unless entity.respond_to?(:name)

    # TODO: levenshtein distance threshold comparison?
    entity.name == self.text
  end

  def linked_name_if_possible
    entity.present? ? entity.name : text
  end

  def dominant_emotion
    return [[:unknown, 1]] if emotions.values.compact.empty? || emotions.values.uniq == [0]

    emotions.sort_by { |emotion, score| score.to_f }.reverse
  end

  def recessive_emotion
    return [[:unknown, 1]] if emotions.values.compact.empty? || emotions.values.uniq == [0]

    emotions.sort_by { |emotion, score| score.to_f }
  end

  def emotions
    {
      sadness: sadness_score,
      joy: joy_score,
      fear: fear_score,
      disgust: disgust_score,
      anger: anger_score
    }
  end
end
