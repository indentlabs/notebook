# Devise's emails are delivered later through AccountMailDeliveryJob (see User#send_devise_notification).
Rails.application.config.to_prepare do
  Devise::Mailer.delivery_job = AccountMailDeliveryJob
end
