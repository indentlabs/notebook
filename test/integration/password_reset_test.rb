require 'test_helper'

class PasswordResetTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    ActionMailer::Base.deliveries.clear
    @user = User.create!(email: "reset-#{SecureRandom.hex(4)}@example.com", password: 'oldpassword1', time_zone: 'UTC')
  end

  test "the link in the reset email changes the password" do
    token = request_reset_link
    submit_new_password(token)

    assert_redirected_to root_path
    assert @user.reload.valid_password?('newpassword1')
  end

  test "an older link explains that it was replaced and offers a new one" do
    old_token = request_reset_link
    request_reset_link
    submit_new_password(old_token)

    assert_response :success
    assert_includes response.body, 'This password reset link has already been used or was replaced by a newer one'
    assert_includes response.body, new_user_password_path
    refute @user.reload.valid_password?('newpassword1')
  end

  private

  def request_reset_link
    perform_enqueued_jobs do
      post user_password_path, params: { user: { email: @user.email } }
    end
    body = ActionMailer::Base.deliveries.last.body.encoded
    CGI.unescape(body[/reset_password_token=([^"&]+)/, 1])
  end

  def submit_new_password(token)
    get edit_user_password_path(reset_password_token: token)
    assert_response :success
    form_token = response.body[/value="([^"]*)" name="user\[reset_password_token\]"/, 1]
    assert_equal token, form_token

    put user_password_path, params: { user: {
      reset_password_token: form_token,
      password: 'newpassword1',
      password_confirmation: 'newpassword1'
    } }
  end
end
