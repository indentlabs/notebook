require 'test_helper'

# Devise's account emails go through the background queue, so a mail server problem can't turn
# signing up, resetting a password or saving account settings into an error page.
class UserAccountEmailDeliveryTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include Devise::Test::IntegrationHelpers

  setup do
    ActionMailer::Base.deliveries.clear
    @user = User.create!(email: "mail-#{SecureRandom.hex(4)}@example.com", password: 'oldpassword1', time_zone: 'UTC')
    clear_enqueued_jobs
  end

  test "password reset emails are queued on the mailers queue instead of sent during the request" do
    assert_enqueued_with(job: AccountMailDeliveryJob, queue: 'mailers') do
      post user_password_path, params: { user: { email: @user.email } }
    end
    assert_empty ActionMailer::Base.deliveries

    perform_enqueued_jobs
    mail = ActionMailer::Base.deliveries.last
    assert_equal [@user.email], mail.to
    assert_match(/reset_password_token=/, mail.body.encoded)
  end

  class FailingDelivery
    def initialize(*); end

    def deliver!(_mail)
      raise Net::SMTPServerBusy, '421 try again later'
    end
  end
  ActionMailer::Base.add_delivery_method :failing_for_test, FailingDelivery

  test "a mail server failure doesn't break the password reset request; the worker raises so Sidekiq retries" do
    old_method = Devise::Mailer.delivery_method
    Devise::Mailer.delivery_method = :failing_for_test

    post user_password_path, params: { user: { email: @user.email } }
    assert_redirected_to new_user_session_path

    assert_raises(Net::SMTPServerBusy) { perform_enqueued_jobs }
  ensure
    Devise::Mailer.delivery_method = old_method
  end

  test "the password changed email is queued once the change is saved" do
    @user.update!(password: 'newpassword1', password_confirmation: 'newpassword1')

    assert_enqueued_jobs 1, only: AccountMailDeliveryJob
    perform_enqueued_jobs
    assert_equal [@user.email], ActionMailer::Base.deliveries.last.to
    assert_match(/password has been changed/, ActionMailer::Base.deliveries.last.body.encoded)
  end

  test "no password changed email when the change is rolled back" do
    User.transaction do
      @user.update!(password: 'newpassword1', password_confirmation: 'newpassword1')
      raise ActiveRecord::Rollback
    end

    assert_no_enqueued_jobs only: AccountMailDeliveryJob
    @user.reload.update!(bio: 'unrelated save afterwards')
    assert_no_enqueued_jobs only: AccountMailDeliveryJob
  end

  test "an email change queues the confirmation for the new address and the notice for the old one" do
    old_email = @user.email
    new_email = "changed-#{SecureRandom.hex(4)}@example.com"
    @user.update!(email: new_email)

    assert_enqueued_jobs 2, only: AccountMailDeliveryJob
    assert_empty ActionMailer::Base.deliveries
    perform_enqueued_jobs

    assert_match(/confirmation_token=/, ActionMailer::Base.deliveries.find { |m| m.to == [new_email] }.body.encoded)
    notice = ActionMailer::Base.deliveries.find { |m| m.to == [old_email] }
    assert notice, 'expected a notice to the old address'
    assert_match(/being changed to #{Regexp.escape(new_email)}/, notice.body.encoded)
  end

  test "repeated saves don't send the same email twice" do
    @user.update!(password: 'newpassword1', password_confirmation: 'newpassword1')
    @user.update!(bio: 'another save')
    @user.touch

    assert_enqueued_jobs 1, only: AccountMailDeliveryJob
  end

  test "the queued job's log line doesn't include the one-time link token" do
    log = StringIO.new
    old_logger = ActiveJob::Base.logger
    ActiveJob::Base.logger = ActiveSupport::TaggedLogging.new(Logger.new(log))

    raw_token = @user.send_reset_password_instructions
    perform_enqueued_jobs

    assert_match(/AccountMailDeliveryJob/, log.string)
    refute_includes log.string, raw_token
  ensure
    ActiveJob::Base.logger = old_logger
  end

  test "an email for an account deleted before it went out is dropped instead of retried" do
    # Serialized the way Sidekiq stores it; the worker deserializes it inside the job, as here.
    payload = AccountMailDeliveryJob.new('Devise::Mailer', 'reset_password_instructions', 'deliver_now', args: [@user, 'token', {}]).serialize
    @user.really_destroy!

    assert_nothing_raised { ActiveJob::Base.execute(payload) }
    assert_empty ActionMailer::Base.deliveries
  end
end
