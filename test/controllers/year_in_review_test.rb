require 'test_helper'

class YearInReviewTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @writer = users(:one)
    @year = Date.current.year - 1
    @start = Time.zone.local(@year)
    @writer.update_columns(created_at: @start)
    sign_in @writer
  end

  test 'past years include both boundaries and omit locked passages and other authors' do
    rows = [
      [@writer, @start, 'Opening', 'The tide was out.', 'private'],
      [@writer, @start + 1.day, 'Empty', '', 'private'],
      [@writer, @start + 1.month, 'Locked', 'Hidden passage', 'password'],
      [@writer, @start.next_year - 1.second, 'Closing', 'Winter fell.', 'private'],
      [@writer, @start.next_year, 'Next year', 'Too late.', 'private'],
      [users(:two), @start, 'Another writer', 'Not mine.', 'public']
    ]
    Document.insert_all!(rows.map do |user, at, title, body, privacy|
      { user_id: user.id, title: title, body: body, privacy: privacy, created_at: at, updated_at: at }
    end)
    get review_year_path(@year)
    assert_response :success
    assert_select '#year-review blockquote', count: 2
    assert_select 'blockquote', /The tide was out/
    assert_select 'blockquote', /Winter fell/
    assert_select '#year-review .wall', count: 0
    refute_match(/Hidden passage|Too late|Not mine/, response.body)
  end

  test "archive groups previews by year and writer" do
    [[@writer, @start, "Early draft"], [@writer, @start.next_year, "New draft"],
     [users(:two), @start, "Other draft"]].each do |user, date, title|
      Document.insert_all!([{ user_id: user.id, title: title, created_at: date, updated_at: date }])
    end
    get year_in_review_path
    assert_response :success
    assert_select ".edition", count: 2
    assert_select ".edition[href=?]", review_year_path(@year), /Early draft/
    assert_select ".edition[href=?]", review_year_path(@year + 1), /New draft/
    refute_includes response.body, "Other draft"
  end

  test 'footer links to adjacent reviews within the available years' do
    @writer.update_columns(created_at: @start.prev_year)
    get review_year_path(@year)
    assert_equal ["← Revisit #{@year - 1}", "All years", "Revisit #{@year + 1} →"], css_select('footer a.revisit').map(&:text)
    assert_select 'footer a.revisit[href=?]', year_in_review_path, 'All years'
    assert_select 'footer a.revisit[href=?]', review_year_path(@year - 1), "← Revisit #{@year - 1}"
    assert_select 'footer a.revisit[href=?]', review_year_path(@year + 1), "Revisit #{@year + 1} →"

    get review_year_path(@year + 1)
    assert_select 'footer a.revisit', count: 2
    assert_select 'footer a.revisit[href=?]', year_in_review_path, 'All years'
    assert_select 'footer a.revisit[href=?]', review_year_path(@year)

    get review_year_path(@year - 1)
    assert_select 'footer a.revisit[href=?]', year_in_review_path
    assert_select 'footer a.revisit[href=?]', review_year_path(@year)
  end

  test 'unavailable years return to the year list' do
    get review_year_path(@year - 1)
    assert_redirected_to year_in_review_path
  end

  test 'counts everything made on December 31, and nothing from the next year' do
    @writer.universes.create!(name: 'New Years Eve world', created_at: @start.next_year - 4.hours)
    @writer.universes.create!(name: 'New Years Day world', created_at: @start.next_year + 5.minutes)

    get review_year_path(@year)

    assert_response :success
    assert_includes response.body, 'New Years Eve world'
    assert_not_includes response.body, 'New Years Day world'
  end

  test 'highlights favor sustained work across types while keeping the first creation chronological' do
    @writer.update_columns(created_at: @start.prev_year)
    pages = [Character, Character, Character, Location, Item, Character].each_with_index.map do |type, i|
      at = i == 2 ? @start - 1.day : @start + i.hours
      owner = i == 5 ? users(:two) : @writer
      type.insert_all!([{ user_id: owner.id, name: "Page #{i}", created_at: at, updated_at: at }])
      type.find_by!(user_id: owner.id, name: "Page #{i}")
    end
    events = [[0, 1, 2, 1440], [0, 1440], [0, 16, 1440], [0], [0], [0, 1440, 2880]].each_with_index.flat_map do |minutes, i|
      minutes.map do |minute|
        at = @start + minute.minutes
        { user_id: @writer.id, content_type: pages[i].class.name, content_id: pages[i].id,
          action: 'updated', created_at: at, updated_at: at }
      end
    end
    ContentChangeEvent.insert_all!(events)
    review = YearInReview.new(@writer, @year)
    assert_equal pages.first, review.first_creation
    assert_equal pages.values_at(2, 3, 4), review.highlights
    get review_year_path(@year)
    assert_response :success
    assert_select '.tiles .note small', /Created December 31, #{@year - 1} · 2 active days in #{@year}/
    refute_includes response.body, 'Page 5'
  end

  test 'highlights fill three slots from one type without activity history' do
    Character.insert_all!(4.times.map do |i|
      { user_id: @writer.id, name: "Fallback #{i}", created_at: @start + i.hours, updated_at: @start }
    end)
    assert_equal ['Fallback 0', 'Fallback 1', 'Fallback 2'], YearInReview.new(@writer, @year).highlights.map(&:name)
  end
end
