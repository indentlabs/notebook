class AttributeField < ApplicationRecord
  acts_as_paranoid
  include Syncable

  validates :name, presence: true

  belongs_to :user
  belongs_to :attribute_category
  has_many :attribute_values, class_name: 'Attribute', dependent: :destroy

  has_many :page_references, dependent: :destroy

  validates_presence_of :user_id

  acts_as_list scope: [:user_id, :attribute_category_id]
  sync_list_siblings :user_id, :attribute_category_id

  include HasAttributes
  include Serendipitous::Concern

  include Authority::Abilities
  self.authorizer_name = 'AttributeAuthorizer'

  attr_accessor :system

  before_validation :ensure_name

  UNDELETEABLE_FIELD_TYPES = %w(name universe tags)
  SETTABLE_FIELD_TYPES     = %w(text_area page_link)

  # todo replace old_column_source etc
  #json :acceptable_page_link_classes

  def self.color
    'amber'
  end

  def self.text_color
    'amber-text'
  end

  def self.icon
    'text_fields'
  end

  # Icon used for a specific attribute field
  def icon
    case self.field_type
    when 'name'
      'fingerprint'
    when 'link'
      'link'
    when 'universe'
      Universe.icon
    when 'textarea'
      'text_fields'
    when 'tags'
      'label'
    else
      'text_fields'
    end
  end

  def self.content_name
    'attribute'
  end

  # Some older built-in fields are named after a column on the page itself
  # (name, universe_id, role...), from before field values were stored as
  # Attributes. A field name is only ever read as one of those columns, never
  # as any other method the page happens to have.
  #
  # Works for page records, ContentPage rows and ContentSerializers (checked
  # against the columns of the page they wrap).
  def self.page_column?(page, field_name)
    record = page.respond_to?(:raw_model) ? page.raw_model : page
    return false unless record.class.respond_to?(:column_names)

    field_name = field_name.to_s
    record.class.column_names.include?(field_name) && page.respond_to?(field_name)
  end

  def self.page_column_value(page, field_name)
    page.public_send(field_name.to_s) if page_column?(page, field_name)
  end

  def humanize
    label
  end

  def private?
    privacy != 'public'
  end

  def system?
    !!self.system
  end

  def name_field?
    self.field_type == 'name'
  end

  def universe_field?
    self.field_type == 'universe'
  end

  def tags_field?
    self.field_type == 'tags'
  end

  private

  def ensure_name
    self.name ||= "#{label}-#{Time.now.to_i}".underscore.gsub(' ', '_')
  end
end
