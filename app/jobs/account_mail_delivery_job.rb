# Sends Devise's account emails (see User#send_devise_notification) from the "mailers" queue.
class AccountMailDeliveryJob < ActionMailer::MailDeliveryJob
  # The arguments include one-time links' raw tokens (password reset, email confirmation),
  # so keep them out of the job log lines.
  self.log_arguments = false

  # The account was deleted before the email went out; there's no one to send it to.
  discard_on ActiveJob::DeserializationError
end
