require 'test_helper'

# The content index sorts, filters and paginates in the database, so it only
# loads the pages it shows.
class Content::IndexPaginationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    UserContentTypeActivator.find_or_create_by!(user: @user, content_type: 'Character')
    Character.where(user_id: @user.id).delete_all
    sign_in @user
  end

  def add(name, **attrs)
    Character.create!({ user: @user, name: name, privacy: 'private' }.merge(attrs))
  end

  # Positions use rindex: the random "answer a question" card can name any page above the list.
  test "favorites come first, then the chosen sort" do
    add('Bravo Hero', updated_at: 3.days.ago)
    add('alpha hero', updated_at: 1.day.ago)
    add('Charlie Hero', favorite: true, updated_at: 5.days.ago)

    get characters_path(sort: 'alphabetical')
    assert_response :success
    body = response.body
    assert body.rindex('Charlie Hero') < body.rindex('alpha hero'), 'favorite should be listed first'
    assert body.rindex('alpha hero') < body.rindex('Bravo Hero'), 'alphabetical sort should ignore case'

    get characters_path
    body = response.body
    assert body.rindex('Charlie Hero') < body.rindex('alpha hero')
    assert body.rindex('alpha hero') < body.rindex('Bravo Hero'), 'default sort is most recently updated'
  end

  test "pages are split 50 to a page with the total counted in the database" do
    now = Time.current
    Character.insert_all(60.times.map { |i| { user_id: @user.id, name: format('Paged %02d', i), page_type: 'Character', privacy: 'private', created_at: now - i.minutes, updated_at: now - i.minutes } })
    Character.insert_all([{ user_id: @user.id, name: 'Archived One', page_type: 'Character', privacy: 'private', archived_at: now, created_at: now, updated_at: now }])

    get characters_path
    assert_response :success
    assert_includes response.body, 'Paged 00'
    assert_includes response.body, 'Paged 49'
    assert_not_includes response.body, 'Paged 50'
    assert_not_includes response.body, 'Archived One'
    assert_includes response.body, 'of 60 items'

    get characters_path(page: 2)
    assert_includes response.body, 'Paged 50'
    assert_includes response.body, 'Paged 59'
    assert_not_includes response.body, 'Paged 49'
  end

  test "collaborators' pages in shared universes are listed too" do
    owner    = users(:two)
    universe = Universe.create!(user: owner, name: 'Shared World', privacy: 'private')
    Contributor.create!(universe: universe, user: @user, email: @user.email)
    Character.create!(user: owner, universe: universe, name: 'Their Shared Hero', privacy: 'private')
    Character.create!(user: owner, name: 'Their Private Hero', privacy: 'private')
    add('My Own Hero')

    get characters_path

    assert_includes response.body, 'My Own Hero'
    assert_includes response.body, 'Their Shared Hero'
    assert_not_includes response.body, 'Their Private Hero'
  end

  test "the index doesn't load every page the user owns" do
    add('Only Hero')
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, payload| queries << payload[:sql] unless payload[:name] == 'SCHEMA' }
    get characters_path
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :success
    assert queries.none? { |sql| sql.include?('UNION ALL') && sql.include?('SELECT id,name') }, 'the index loaded the full page list'
  end
end
