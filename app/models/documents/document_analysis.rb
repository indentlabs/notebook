class DocumentAnalysis < ApplicationRecord
  belongs_to :document
  has_many :document_entities,   dependent: :destroy
  has_many :document_concepts,   dependent: :destroy
  has_many :document_categories, dependent: :destroy

  serialize :words_per_sentence, coder: LegacyYamlColumn.new(Array)
  serialize :n_syllable_words,   coder: LegacyYamlColumn.new(Hash)

  serialize :hate_trigger_words,      coder: LegacyYamlColumn.new(Array)
  serialize :profanity_trigger_words, coder: LegacyYamlColumn.new(Array)
  serialize :sex_trigger_words,       coder: LegacyYamlColumn.new(Array)
  serialize :violence_trigger_words,  coder: LegacyYamlColumn.new(Array)

  # usage: analysis.pos_percentage(:adjective) => 23.4
  def pos_percentage(pos_symbol)
    return 0.0 if word_count.nil? || word_count == 0
    (send(pos_symbol.to_s + '_count').to_f / word_count * 100).round(2)
  end

  def complete?
    self.completed_at.present?
  end

  def has_sentiment_scores?
    [joy_score, sadness_score, fear_score, disgust_score, anger_score].compact.any?
  end

  def self.icon
    'bar_chart'
  end

  def self.text_color
    'text-orange-500'
  end

  def self.color
    'bg-orange-500'
  end
end