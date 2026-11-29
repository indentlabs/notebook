require 'test_helper'

# Tag filtering and sorting on /timelines. A tag used on several timelines
# should be listed once, and filtering by it should show every one of them.
class TimelineIndexTagFilterTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner = users(:one)
    sign_in @owner

    @season_one = Timeline.create!(name: "Season One",    user: @owner)
    @season_two = Timeline.create!(name: "Season Two",    user: @owner)
    @episode    = Timeline.create!(name: "Pilot Episode", user: @owner)
    @untagged   = Timeline.create!(name: "Untagged Plot", user: @owner)

    [@season_one, @season_two].each { |timeline| timeline.update_tags(["Season"]) }
    @episode.update_tags(["Episode"])
  end

  # Timeline names in the order the list shows them (the sidebar's "recent" list aside)
  def listed_names
    css_select('h3[title]').map { |heading| heading['title'] }.uniq
  end

  test "a tag on several timelines is listed once in the filter menu" do
    get timelines_path

    assert_response :success
    assert_select 'input[name="tag[]"][value="season"]', count: 1
    assert_select 'input[name="tag[]"][value="episode"]', count: 1
  end

  test "filtering by a shared tag shows every timeline with it" do
    get timelines_path(tag: ["season"])

    assert_response :success
    assert_includes response.body, "Season One"
    assert_includes response.body, "Season Two"
    assert_not_includes response.body, "Pilot Episode"
    assert_not_includes response.body, "Untagged Plot"
    assert_select 'input[name="tag[]"][value="season"][checked]'
  end

  test "the Filtered by chip removes just that tag" do
    get timelines_path(tag: %w[season episode])

    assert_select "a[title='Stop filtering by Season'][href=?]", timelines_path(tag: ["episode"])
    assert_select "a[title='Stop filtering by Episode'][href=?]", timelines_path(tag: ["season"])
  end

  test "older links using slug[] or a single tag= still filter" do
    get timelines_path(slug: ["episode"])
    assert_includes response.body, "Pilot Episode"
    assert_not_includes response.body, "Season One"

    get timelines_path(tag: "episode")
    assert_includes response.body, "Pilot Episode"
    assert_not_includes response.body, "Season One"
  end

  test "sorting keeps the tag filter and actually sorts" do
    get timelines_path(tag: ["season"], sort: 'alphabetical')

    assert_response :success
    assert_equal ["Season One", "Season Two"], listed_names
    assert_select "a[href=?]", timelines_path(tag: ["season"], sort: 'created_at')
  end

  test "sorting by events puts the busiest timeline first" do
    3.times { |i| @season_two.timeline_events.create!(title: "Event #{i}") }

    get timelines_path(sort: 'events')

    assert_equal "Season Two", listed_names.first
  end

  test "saving a timeline without sending tags leaves its tags alone" do
    patch timeline_path(@season_one), params: { timeline: { name: "Season One, renamed" } }, as: :json

    assert_response :success
    assert_equal ["Season"], @season_one.page_tags.pluck(:tag)
  end
end
