require 'test_helper'

# Every signed-in page draws sidebar counts. They must come from count queries,
# not from loading every page the user owns, and the pages that do load the
# full list (editors, Recent Activity) must not look up images one page at a time.
class SidebarPageLoadTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    %w[Character Location].each { |type| UserContentTypeActivator.find_or_create_by!(user: @user, content_type: type) }
    @universe = Universe.create!(user: @user, name: 'Counted Universe', privacy: 'private')
    sign_in @user
  end

  def add_characters(count, **attrs)
    now = Time.current
    Character.insert_all(count.times.map { |i| { user_id: @user.id, name: "Bulk #{i} #{SecureRandom.hex(3)}", page_type: 'Character', privacy: 'private', created_at: now, updated_at: now }.merge(attrs) })
  end

  test "content_counts counts live pages per type and respects the universe filter" do
    add_characters(3)
    add_characters(2, universe_id: @universe.id)
    add_characters(1, deleted_at: Time.current)
    add_characters(1, archived_at: Time.current)
    Location.create!(user: @user, name: 'Counted Location', universe: @universe)

    counts = @user.content_counts(content_types: %w[Character Location])
    live = ->(klass) { klass.where(user_id: @user.id, deleted_at: nil, archived_at: nil).count }
    assert_equal live.call(Character), counts['Character']
    assert_equal live.call(Location), counts['Location']
    assert_operator counts['Character'], :>=, 5

    scoped = @user.content_counts(content_types: %w[Character Location Universe], universe_id: @universe.id)
    assert_equal 2, scoped['Character']
    assert_equal 1, scoped['Location']
    assert_operator scoped['Universe'], :>=, 1, 'universes are counted whatever the universe filter'
  end

  test "a plain page shows sidebar counts without loading any pages" do
    add_characters(5)
    expected = @user.content_counts(content_types: ['Character'])['Character']

    queries = capture_queries { get help_center_path }

    assert_response :success
    assert_includes response.body, number_with_delimiter(expected)
    assert queries.none? { |sql| full_page_list?(sql) },
           "expected no full page list on a plain page, got:\n#{queries.grep(/UNION ALL/).join("\n")}"
  end

  test "the character editor's image queries don't grow with the number of pages" do
    character = Character.create!(user: @user, name: 'Edited Character')
    add_characters(5)
    small = image_query_count { get edit_character_path(character) }
    assert_response :success

    add_characters(25)
    large = image_query_count { get edit_character_path(character) }
    assert_response :success

    assert_operator large, :<=, small, 'image queries grew with the number of linkable pages'
  end

  test "Recent Activity's image queries don't grow with the number of pages" do
    add_characters(5)
    small = image_query_count { get recent_content_path }
    assert_response :success

    add_characters(40)
    large = image_query_count { get recent_content_path }
    assert_response :success

    assert_operator large, :<=, small, 'image queries grew with the number of pages owned'
  end

  test "pages listed without an image fall back to their type's placeholder" do
    add_characters(1)
    row = @user.content(content_types: ['Character'])['Character'].first

    assert_includes row.cover_image_url(:square, include_private: true), 'card-headers/characters'
  end

  test "a show page resolves linked pages without loading every page" do
    character = Character.create!(user: @user, name: 'Linking Character', privacy: 'private')
    target    = Location.create!(user: @user, name: 'Linked Harbor Town', privacy: 'private')
    category  = AttributeCategory.create!(user: @user, name: 'overview', label: 'Overview', entity_type: 'character')
    field     = AttributeField.create!(user: @user, attribute_category: category, label: 'Home', name: 'home', field_type: 'link')
    patch "/internal/link_field_update/#{field.id}", params: { entity: { entity_type: 'Character', entity_id: character.id }, attribute_field: { linked_pages: ["Location-#{target.id}"] } }, as: :json
    assert_response :success
    add_characters(5)

    queries = capture_queries { get character_path(character) }

    assert_response :success
    assert_includes response.body, 'Linked Harbor Town'
    assert queries.none? { |sql| full_page_list?(sql) }, "expected no full page list on a show page, got:\n#{queries.select { |q| full_page_list?(q) }.join("\n")}"
  end

  test "the mention list sends each type's details once and every page's name" do
    add_characters(6)
    names = Character.where(user_id: @user.id).pluck(:name)

    get '/my/dashboard'

    assert_response :success
    payload = response.body[/window\.notebookLinkables = \(function.*?\}\)\((\{.*?\})\);/m, 1]
    assert payload, 'mention list payload not found'
    data = JSON.parse(payload)
    assert_equal names.sort, data['pages']['Character'].map(&:first).sort
    assert_includes data['types']['Character']['placeholder'], 'card-headers/characters'
    assert_equal data['types'].size, payload.scan('"icon"').size, 'icons should be sent once per type, not per page'
  end

  private

  def full_page_list?(sql)
    sql.include?('UNION ALL') && sql.include?('SELECT id,name')
  end

  include ActionView::Helpers::NumberHelper

  def image_query_count(&block)
    capture_queries(&block).count { |sql| sql.include?('"image_uploads"') || sql.include?('"basil_commissions"') }
  end

  def capture_queries
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |_name, _start, _finish, _id, payload|
      next if payload[:name] == 'SCHEMA' || payload[:cached]
      queries << payload[:sql]
    end
    yield
    queries
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
