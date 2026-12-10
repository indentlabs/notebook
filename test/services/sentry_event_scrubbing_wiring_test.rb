require 'test_helper'
require 'sentry/test_helper'

# The scrubber is hooked into the real Sentry configuration: an event captured
# during a request goes out with credentials filtered.
class SentryEventScrubbingWiringTest < ActiveSupport::TestCase
  include Sentry::TestHelper

  setup { setup_sentry_test }
  teardown { teardown_sentry_test }

  test "events captured during a request are sent with credentials filtered" do
    env = Rack::MockRequest.env_for(
      '/users/password/edit?reset_password_token=abc123&locale=en',
      method: 'POST',
      params: { 'user' => { 'password' => 'hunter22', 'email' => 'a@example.com' }, 'promo_code' => 'PP-SECRET' },
      'HTTP_AUTHORIZATION' => 'Bearer tok_secret',
      'HTTP_COOKIE' => '_notebook_session=sess_secret',
      'HTTP_USER_AGENT' => 'TestAgent'
    )
    Sentry.get_current_scope.set_rack_env(env)

    Sentry.capture_message('something went wrong')

    event = sentry_events.last
    assert event, 'expected Sentry to send the event'
    payload = event.to_json_compatible.to_s
    %w(abc123 hunter22 PP-SECRET tok_secret sess_secret).each do |secret|
      refute_includes payload, secret
    end
    assert_includes payload, 'a@example.com'
    assert_includes payload, 'TestAgent'
  end

  test "scrubbing problems never stop an error from being reported" do
    env = Rack::MockRequest.env_for('/plan', method: 'POST', input: '{not json', 'CONTENT_TYPE' => 'application/json')
    env['QUERY_STRING'] = 'token=%E0%A4%A&page=%'
    Sentry.get_current_scope.set_rack_env(env)

    Sentry.capture_message('odd request')

    assert sentry_events.last, 'expected the event to still be sent'
  end
end
