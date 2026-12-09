require 'test_helper'

class TimeZoneSettingsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = User.create!(email: 'time_zones@example.com', password: 'password123')
  end

  def device_zone(iana, chosen: nil)
    patch users_update_timezone_path, params: { iana: iana, chosen: chosen }.compact, as: :json
  end

  test "an account still on UTC follows the device it's used on" do
    sign_in @user
    device_zone('America/Toronto')

    assert_response :success
    assert_equal 'Eastern Time (US & Canada)', @user.reload.time_zone
    refute @user.time_zone_chosen?
  end

  test "a time zone the writer picked is never changed automatically" do
    @user.update!(time_zone: 'UTC', time_zone_chosen_at: 1.day.ago)
    sign_in @user
    device_zone('America/Toronto')

    assert_equal({ 'time_zone' => 'UTC', 'updated' => false }, response.parsed_body)
    assert_equal 'UTC', @user.reload.time_zone
  end

  test "an account already following a device isn't moved to another one automatically" do
    @user.update!(time_zone: 'Tokyo')
    sign_in @user
    device_zone('America/Toronto')

    assert_equal 'Tokyo', @user.reload.time_zone
  end

  test "switching when asked sets the device's zone as the writer's choice" do
    @user.update!(time_zone: 'Tokyo', time_zone_chosen_at: 1.month.ago)
    sign_in @user
    device_zone('America/Toronto', chosen: true)

    assert_equal 'Eastern Time (US & Canada)', @user.reload.time_zone
    assert_in_delta Time.current, @user.time_zone_chosen_at, 5.seconds
  end

  test "something that isn't a time zone is refused" do
    sign_in @user
    device_zone('Mars/Olympus_Mons', chosen: true)

    assert_response :unprocessable_entity
    assert_equal 'UTC', @user.reload.time_zone
  end

  test "new accounts start in the time zone of the device they sign up on" do
    post user_registration_path, params: { user: { email: 'new_writer@example.com', password: 'password123',
                                                   password_confirmation: 'password123', device_time_zone: 'Asia/Calcutta' } }

    user = User.find_by(email: 'new_writer@example.com')
    assert_equal 'Kolkata', user.time_zone
    refute user.time_zone_chosen?
  end

  test "saving the time zone setting is choosing it" do
    sign_in @user
    patch user_registration_path, params: { user: { time_zone: 'UTC' } }

    assert @user.reload.time_zone_chosen?
  end

  test "signed-in pages carry the time zone check, except the preferences page with its own" do
    @user.update!(time_zone: 'Pacific Time (US & Canada)')
    sign_in @user

    get writing_activity_path
    assert_select '[data-controller="time-zone-check"][data-time-zone-check-zone-iana-value="America/Los_Angeles"]'
    assert_includes response.body, 'Your writing days end at midnight Pacific Time (US &amp; Canada)'

    get user_preferences_path(@user)
    assert_select '[data-controller="time-zone-check"]', count: 0
    assert_select '[data-controller="timezone-detector"]'
  end
end
