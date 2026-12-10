# Which of a user's universes an API token or connected app may use, stored as a short string
# on ApiKey, Doorkeeper grants and Doorkeeper tokens:
#
#   nil / "all unassigned"  every universe, plus pages that aren't in a universe (the default)
#   "all"                   every universe, but not pages outside one
#   "12 15 unassigned"      universes 12 and 15, plus pages outside any universe
#   "12"                    only universe 12
#
# It only narrows what the user can already see and edit; permissions still apply on top.
class UniverseScope
  ALL        = 'all'.freeze
  UNASSIGNED = 'unassigned'.freeze

  attr_reader :universe_ids

  def self.parse(value)
    new(value)
  end

  def self.everything
    new(nil)
  end

  # From form fields: mode "all" or "some", a list of universe ids, and whether pages outside a
  # universe are included. Ids the user can't use are dropped.
  def self.from_form(user:, mode:, universe_ids:, include_unassigned:)
    parts = []
    if mode.to_s == 'some'
      usable = Universe.where(user_id: user.id).pluck(:id) + user.contributable_universe_ids
      parts.concat(Array(universe_ids).map(&:to_i).select { |id| usable.include?(id) }.uniq.sort)
    else
      parts << ALL
    end
    parts << UNASSIGNED if ActiveModel::Type::Boolean.new.cast(include_unassigned)
    new(parts.join(' ').presence || 'none')
  end

  def initialize(value)
    tokens = value.nil? ? [ALL, UNASSIGNED] : value.to_s.split
    @all                = tokens.include?(ALL)
    @include_unassigned = tokens.include?(UNASSIGNED)
    @universe_ids       = @all ? nil : tokens.grep(/\A\d+\z/).map(&:to_i)
  end

  def all_universes?
    @all
  end

  def include_unassigned?
    @include_unassigned
  end

  def everything?
    all_universes? && include_unassigned?
  end

  # Whether something in `universe_id` (nil for "not in a universe") is in scope
  def covers?(universe_id)
    return include_unassigned? if universe_id.blank?

    all_universes? || universe_ids.include?(universe_id.to_i)
  end

  # Whether a page, document or universe is in scope
  def covers_record?(record)
    universe_id = record.is_a?(Universe) ? record.id : record.try(:universe_id)
    covers?(universe_id)
  end

  # Narrows a relation of pages or documents (or universes) to what's in scope
  def apply(relation)
    return relation if everything?

    if relation.klass == Universe
      return relation if all_universes?

      return relation.where(id: universe_ids)
    end

    in_universes = all_universes? ? relation.where.not(universe_id: nil) : relation.where(universe_id: universe_ids)
    include_unassigned? ? in_universes.or(relation.where(universe_id: nil)) : in_universes
  end

  # This scope plus one more universe (e.g. one the connection just created)
  def with_universe(universe_id)
    return self if all_universes?

    parts = (universe_ids + [universe_id.to_i]).uniq.sort.map(&:to_s)
    parts << UNASSIGNED if include_unassigned?
    self.class.new(parts.join(' '))
  end

  def to_s
    return nil if everything?

    parts = all_universes? ? [ALL] : universe_ids.map(&:to_s)
    parts << UNASSIGNED if include_unassigned?
    parts.join(' ').presence || 'none'
  end

  # A sentence for settings pages
  def describe
    return 'All universes and unassigned pages' if everything?

    names = all_universes? ? ['All universes'] : Universe.where(id: universe_ids).order(:name).pluck(:name)
    names = ['No universes'] if names.empty?
    names << 'pages outside a universe' if include_unassigned?
    names.to_sentence
  end
end
