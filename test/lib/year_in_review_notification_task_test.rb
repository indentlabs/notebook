require 'test_helper'
require 'rake'

class YearInReviewNotificationTaskTest < ActiveSupport::TestCase
  TASK = 'one_off:year_in_review_notification'.freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?(TASK)
    travel_to Time.utc(2026, 12, 28, 12)
  end

  test 'sends every user one notification linking to their review of this year' do
    run_task

    assert_equal User.pluck(:id).sort, sent(2026).pluck(:user_id).sort

    notification = users(:one).notifications.find_by!(reference_code: 'year-in-review-2026')
    assert_equal '/my/data/yearly/2026', notification.passthrough_link
    assert_includes notification.display_message_html, 'Your 2026 Year in Review is now available!'
    assert_equal Time.current, notification.happened_at
    assert_nil notification.viewed_at
  end

  test 'running it again only reaches users who were missed' do
    run_task
    users(:one).notifications.where(reference_code: 'year-in-review-2026').delete_all

    assert_difference -> { Notification.count }, 1 do
      run_task
    end
    assert_equal 1, sent(2026).where(user_id: users(:one).id).count
  end

  test 'skips deleted accounts' do
    users(:one).update_columns(deleted_at: Time.current)
    run_task

    assert_empty sent(2026).where(user_id: users(:one).id)
  end

  test 'in January it still announces the year that just ended' do
    travel_to Time.utc(2027, 1, 1, 0, 30)
    run_task

    assert_equal User.count, sent(2026).count
    assert_empty sent(2027)
  end

  test 'each year gets its own notification' do
    run_task
    travel_to Time.utc(2027, 12, 28)
    run_task

    assert_equal User.count, sent(2026).count
    assert_equal User.count, sent(2027).count
  end

  private

  def sent(year)
    Notification.where(reference_code: "year-in-review-#{year}")
  end

  def run_task
    Rake::Task[TASK].reenable
    capture_io { Rake::Task[TASK].invoke }
  end
end
