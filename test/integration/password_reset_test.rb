require 'test_helper'

class PasswordResetTest < ActionDispatch::IntegrationTest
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

  test "asking again right away does not send a second email or break the first link" do
    first_token = request_reset_link
    post user_password_path, params: { user: { email: @user.email } }

    assert_equal 1, ActionMailer::Base.deliveries.size
    submit_new_password(first_token)
    assert @user.reload.valid_password?('newpassword1')
  end

  test "asking again after the resend window sends a new link and retires the old one" do
    old_token = request_reset_link
    travel User::PASSWORD_RESET_RESEND_WINDOW + 1.minute do
      request_reset_link
      submit_new_password(old_token)
    end

    assert_equal 2, ActionMailer::Base.deliveries.size
    assert_response :success
    assert_includes response.body, 'This password reset link has already been used or was replaced by a newer one'
    assert_includes response.body, new_user_password_path
    refute @user.reload.valid_password?('newpassword1')
  end

  private

  def request_reset_link
    post user_password_path, params: { user: { email: @user.email } }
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
