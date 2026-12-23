require 'test_helper'

class ReviewChartsTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @user.update_columns(created_at: Time.zone.local(2023))
    @doc = Document.create!(user: @user, title: 'A winter story')
  end

  test 'monthly totals reconcile revisions and adjustments with the annual review' do
    [[Date.new(2024, 1, 31), 0, 100], [Date.new(2024, 2, 1), 100, 60],
     [Date.new(2024, 2, 29), 60, 75], [Date.new(2024, 3, 1), 75, 85]].each do |date, before, after|
      WordCountUpdate.create!(user: @user, entity: @doc, for_date: date,
                              starting_word_count: before, word_count: after)
    end
    WordCountUpdate.create!(user: @user, entity_type: WordCountUpdate::MANUAL_ADJUSTMENT, entity_id: 0,
                            for_date: Date.new(2024, 3, 1), word_count: -5)
    charts = ReviewCharts.new(@user, 2024)
    assert_equal [100, 75, 80], charts.progress[2024].first(3)
    assert_equal WordCountUpdate.words_written_in_range(@user, Date.new(2024).all_year), charts.history[2024]
    assert_equal [Date.new(2024, 2, 29), Date.new(2024, 3, 1)], charts.streak
    assert_equal 5, charts.daily[Date.new(2024, 3, 1)].first
  end

  test 'visits deduplicate edit dates and exclude other authors' do
    3.times do |i|
      at = Time.zone.local(2024, 1, i + 1)
      ContentChangeEvent.insert_all!([@user, @user, users(:two)].map do |writer|
        { user_id: writer.id, content_type: 'Document', content_id: @doc.id, action: 'updated',
          created_at: at, updated_at: at }
      end)
    end
    charts = YearInReview.new(@user, 2024).charts
    assert_equal [[@doc, 3]], charts.revisited
    assert_equal 2, charts.daily[Date.new(2024, 1, 1)].last
  end
end
