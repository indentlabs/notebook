require 'test_helper'

# The tag filter on /timelines: a tag used on several timelines should be
# listed once, and filtering by it should show every timeline that has it.
class TimelineIndexTagFilterTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner = users(:one)
    sign_in @owner

    @season_one   = Timeline.create!(name: "Season One",   user: @owner)
    @season_two   = Timeline.create!(name: "Season Two",   user: @owner)
    @episode      = Timeline.create!(name: "Pilot Episode", user: @owner)
    @untagged     = Timeline.create!(name: "Untagged Plot", user: @owner)

    [@season_one, @season_two].each do |timeline|
      timeline.page_tags.create!(tag: "Season", slug: "season", user: @owner)
    end
    @episode.page_tags.create!(tag: "Episode", slug: "episode", user: @owner)
  end

  test "a tag on several timelines is listed once in the filter" do
    get timelines_path

    assert_response :success
    assert_equal 1, response.body.scan('value="season"').size
    assert_equal 1, response.body.scan('value="episode"').size
  end

  test "filtering by a shared tag shows every timeline with it" do
    get timelines_path(slug: ["season"])

    assert_response :success
    assert_includes response.body, "Season One"
    assert_includes response.body, "Season Two"
    assert_not_includes response.body, "Pilot Episode"
    assert_not_includes response.body, "Untagged Plot"
    assert_includes response.body, 'checked'
  end

  test "older tag= links still filter" do
    get timelines_path(tag: "episode")

    assert_response :success
    assert_includes response.body, "Pilot Episode"
    assert_not_includes response.body, "Season One"
  end
end
