require 'test_helper'

class PageTagFilterTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)

    @season_one = Timeline.create!(name: "Season One", user: @user)
    @season_two = Timeline.create!(name: "Season Two", user: @user)
    @pilot      = Timeline.create!(name: "Pilot",      user: @user)
    @untagged   = Timeline.create!(name: "Untagged",   user: @user)

    tag(@season_one, "Season")
    tag(@season_two, "Season")
    tag(@pilot, "Episode")
    tag(@pilot, "Season")

    @all = Timeline.where(id: [@season_one, @season_two, @pilot, @untagged].map(&:id))
  end

  def tag(page, name)
    page.page_tags.create!(tag: name, slug: PageTagService.slug_for(name), user: @user)
  end

  def filter(pages = @all, slugs: [])
    PageTagFilter.new(pages, page_type: 'Timeline', slugs: slugs)
  end

  test "lists each tag once, alphabetically, however many pages use it" do
    assert_equal %w[Episode Season], filter.available_tags.map(&:tag)
  end

  test "only lists tags on the given pages" do
    assert_equal %w[Season], filter(Timeline.where(id: @season_one.id)).available_tags.map(&:tag)
  end

  test "with nothing chosen, returns the pages untouched" do
    assert_not filter.active?
    assert_same @all, filter.pages
    assert_empty filter.selected_tags
  end

  test "keeps every page with the chosen tag, not just the first" do
    assert_equal [@season_one, @season_two, @pilot].sort_by(&:id), filter(slugs: ['season']).pages.sort_by(&:id)
  end

  test "keeps pages with any of several chosen tags" do
    pages = filter(slugs: %w[episode season]).pages

    assert_equal 3, pages.size
    assert_not_includes pages, @untagged
  end

  test "selected_tags are the chosen tags, once each" do
    assert_equal %w[Season], filter(slugs: ['season']).selected_tags.map(&:tag)
  end

  test "a relation stays a chainable relation" do
    pages = filter(slugs: ['episode']).pages

    assert_kind_of ActiveRecord::Relation, pages
    assert_equal [@pilot], pages.where(name: "Pilot").to_a
  end

  test "an ordered relation filters the same" do
    assert_equal [@pilot], filter(@all.order(name: :desc), slugs: ['episode']).pages.to_a
  end

  test "an array of pages stays an array" do
    pages = filter(@all.to_a, slugs: ['episode']).pages

    assert_kind_of Array, pages
    assert_equal [@pilot], pages
  end
end
