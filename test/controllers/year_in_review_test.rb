require 'test_helper'

class YearInReviewTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    sign_in @user
  end

  test 'counts everything made on December 31, and nothing from the next year' do
    @user.universes.create!(name: 'New Years Eve world', created_at: Time.utc(2025, 12, 31, 20))
    @user.universes.create!(name: 'New Years Day world', created_at: Time.utc(2026, 1, 1, 0, 5))

    get review_year_path(2025)

    assert_response :success
    assert_includes response.body, 'New Years Eve world'
    assert_not_includes response.body, 'New Years Day world'
  end
end
