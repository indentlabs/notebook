Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # The test environment is used exclusively to run your application's
  # test suite. You never need to work with it otherwise. Remember that
  # your test database is "scratch space" for the test suite and is wiped
  # and recreated between test runs. Don't rely on the data there!
  config.cache_classes = true

  # Locally, don't eager load: it keeps running a single test fast. On CI
  # (GitHub Actions sets CI=true), load every file up front, the way production
  # does, so a typo'd constant or syntax error in a file no test touches still
  # fails the build instead of 500ing in production.
  config.eager_load = ENV['CI'].present?

  # Configure public file server for tests with Cache-Control for performance.
  config.public_file_server.enabled = true
  config.public_file_server.headers = {
    'Cache-Control' => "public, max-age=#{1.hour.to_i}"
  }

  # Show full error reports and disable caching.
  config.consider_all_requests_local       = true
  config.action_controller.perform_caching = false

  # Raise exceptions instead of rendering exception templates.
  config.action_dispatch.show_exceptions = :none

  # Disable request forgery protection in test environment. The browser tests
  # (bin/browser_tests) keep it on, as in production, so pages carry the CSRF
  # token their scripts send.
  config.action_controller.allow_forgery_protection = ENV['BROWSER_TESTS'].present?

  # Store uploaded files on the local file system in a temporary directory
  config.active_storage.service = :test

  config.action_mailer.perform_caching = false

  # Tell Action Mailer not to deliver emails to the real world.
  # The :test delivery method accumulates sent emails in the
  # ActionMailer::Base.deliveries array.
  config.action_mailer.delivery_method = :test

  # Use the :test queue adapter so jobs are not sent to Redis/Sidekiq.
  config.active_job.queue_adapter = :test

  # Keep Paperclip files written by tests out of public/system, where they
  # would collide with (and be deleted alongside) development uploads.
  config.paperclip_defaults = {
    path: ':rails_root/tmp/test_uploads/:class/:attachment/:id_partition/:style/:filename',
    url:  '/test_uploads/:class/:attachment/:id_partition/:style/:filename'
  }

  # Print deprecation notices to the stderr.
  config.active_support.deprecation = :stderr

  # Raises error for missing translations
  # config.action_view.raise_on_missing_translations = true

  # Match production's changelog serialization so updating an Attribute can load prior ContentChangeEvents
  config.active_record.use_yaml_unsafe_load = true

  # Set test-mode Stripe API key
  Stripe.api_key = "We-don't-want-to-actually-hit-Stripe-from-tests"
  config.stripe_publishable_key = 'pk_test_eXI4iyJ2gR9UOGJyJERvDlHF'

  # Queue document background jobs immediately rather than debouncing them (see Document#enqueue_debounced)
  config.x.document_job_debounce = 0
end
