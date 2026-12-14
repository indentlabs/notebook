require 'test_helper'

class AccountSettingsUpdateTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    sign_in @user
    ActionMailer::Base.deliveries.clear
  end

  # Account emails are sent from the background queue; run it so they land in deliveries.
  def update_account(**user_params)
    perform_enqueued_jobs do
      put user_registration_path, params: { user: user_params }
    end
  end

  test "changing email needs the current password" do
    update_account(email: 'new@example.com')

    assert_response :unprocessable_entity
    assert_equal 'user.one@example.com', @user.reload.email
    assert_nil @user.unconfirmed_email
  end

  test "changing email waits for the new address to be confirmed, and tells the old one" do
    # Confirmation emails go out from Sidekiq (User#send_devise_notification)
    perform_enqueued_jobs do
      update_account(email: 'new@example.com', current_password: 'password')
    end

    @user.reload
    assert_equal 'user.one@example.com', @user.email
    assert_equal 'new@example.com', @user.unconfirmed_email

    recipients = ActionMailer::Base.deliveries.map(&:to).flatten
    assert_includes recipients, 'new@example.com'
    assert_includes recipients, 'user.one@example.com'

    token = ActionMailer::Base.deliveries.find { |m| m.to == ['new@example.com'] }.body.to_s[/confirmation_token=([^"&]+)/, 1]
    get user_confirmation_path(confirmation_token: token)
    assert_equal 'new@example.com', @user.reload.email
  end

  test "changing password needs the current password" do
    update_account(password: 'newpassword', password_confirmation: 'newpassword')
    assert_response :unprocessable_entity
    assert @user.reload.valid_password?('password')

    update_account(password: 'newpassword', password_confirmation: 'newpassword', current_password: 'wrong')
    assert_response :unprocessable_entity
    assert @user.reload.valid_password?('password')

    update_account(password: 'newpassword', password_confirmation: 'newpassword', current_password: 'password')
    assert @user.reload.valid_password?('newpassword')
    assert_includes ActionMailer::Base.deliveries.map(&:to).flatten, 'user.one@example.com'
  end

  test "other settings save without a password, even with the unchanged email in the form" do
    update_account(email: 'User.One@example.com', bio: 'Hello there')

    assert_equal 'Hello there', @user.reload.bio
    assert_equal 'user.one@example.com', @user.email
  end

  test "existing and new accounts can sign in without confirming" do
    sign_out @user
    post user_session_path, params: { user: { email: 'user.one@example.com', password: 'password' } }
    assert_redirected_to root_path

    sign_out :user
    ActionMailer::Base.deliveries.clear
    perform_enqueued_jobs do
      post user_registration_path, params: { user: { email: 'brand-new@example.com', password: 'password', password_confirmation: 'password' } }
    end
    # New accounts get a confirmation email, but don't need it to sign in (only to publish).
    assert ActionMailer::Base.deliveries.any? { |m| m.to == ['brand-new@example.com'] && m.subject =~ /confirm/i }
    assert User.find_by(email: 'brand-new@example.com').active_for_authentication?
  end

  test "a wrong current password changes nothing and keeps the user on the page they were on" do
    update_account(email: 'new@example.com', current_password: 'wrong')
    assert_response :unprocessable_entity
    assert_includes response.body, 'settings-form'
    assert_nil @user.reload.unconfirmed_email

    update_account(password: 'newpassword', password_confirmation: 'newpassword', current_password: 'wrong')
    assert_response :unprocessable_entity
    assert_select '#user_password_confirmation' # the password page, not the main settings page
    assert @user.reload.valid_password?('password')
  end

  test "a password change signs the user back in and tells them by email" do
    update_account(password: 'newpassword', password_confirmation: 'newpassword', current_password: 'password')

    assert_response :redirect
    assert @user.reload.valid_password?('newpassword')
    assert_includes ActionMailer::Base.deliveries.map(&:to).flatten, 'user.one@example.com'
    get edit_user_registration_path
    assert_response :success
  end

  test "forgotten-password resets still work for accounts that never confirmed an email" do
    sign_out @user
    @user.update_columns(confirmed_at: nil) # fixtures are confirmed, like every account from before confirmations

    perform_enqueued_jobs do
      post user_password_path, params: { user: { email: 'user.one@example.com' } }
    end
    token = ActionMailer::Base.deliveries.last.body.to_s[/reset_password_token=([^"&]+)/, 1]
    assert token, 'expected a reset email'

    put user_password_path, params: { user: { reset_password_token: token, password: 'resetpass', password_confirmation: 'resetpass' } }
    assert @user.reload.valid_password?('resetpass')
  end
end
