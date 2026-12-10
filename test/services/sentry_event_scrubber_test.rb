require 'test_helper'

class SentryEventScrubberTest < ActiveSupport::TestCase
  FILTERED = SentryEventScrubber::FILTERED

  def log_filter
    ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
  end

  test 'log filter hides credentials and payment params' do
    filtered = log_filter.filter(
      'user' => { 'password' => 'x', 'reset_password_token' => 'x', 'email' => 'a@example.com' },
      'stripeToken' => 'x', 'PayerID' => 'x', 'token' => 'x', 'promo_code' => 'x', 'code' => 'x',
      'client_secret' => 'x', 'refresh_token' => 'x', 'code_verifier' => 'x', 'api_key' => 'x',
      'reference_code' => 'keep', 'page' => '2'
    )

    assert_equal FILTERED, filtered['user']['password']
    assert_equal FILTERED, filtered['user']['reset_password_token']
    assert_equal 'a@example.com', filtered['user']['email']
    %w(stripeToken PayerID token promo_code code client_secret refresh_token code_verifier api_key).each do |key|
      assert_equal FILTERED, filtered[key], "expected #{key} to be filtered"
    end
    assert_equal 'keep', filtered['reference_code']
    assert_equal '2', filtered['page']
  end

  test 'log filter still hides document bodies' do
    filtered = log_filter.filter('document' => { 'body' => 'secret writing', 'title' => 'Ch 1' })
    assert_equal FILTERED, filtered['document']['body']
    assert_equal 'Ch 1', filtered['document']['title']
  end

  test 'filter_url filters only sensitive query values' do
    assert_equal '/users/password/edit?reset_password_token=[FILTERED]&locale=en',
                 SentryEventScrubber.filter_url('/users/password/edit?reset_password_token=abc&locale=en')
    assert_equal '/plain/path', SentryEventScrubber.filter_url('/plain/path')
  end

  def request_interface(path, params: nil, input: nil, headers: {})
    env = Rack::MockRequest.env_for(path, { method: 'POST', params: params, input: input }.compact.merge(headers))
    Sentry::RequestInterface.new(env: env, send_default_pii: true, rack_env_whitelist: [])
  end

  test 'scrubs form posts, query strings, cookies and credential headers' do
    request = request_interface(
      '/paypal/complete?token=abc&PayerID=def&page=2',
      params: { 'stripeToken' => 'tok_1', 'months' => '3' },
      headers: { 'HTTP_COOKIE' => '_notebook_session=abc', 'HTTP_AUTHORIZATION' => 'Bearer abc', 'HTTP_USER_AGENT' => 'test' }
    )
    event = Struct.new(:request).new(request)

    SentryEventScrubber.scrub_event(event)

    assert_equal FILTERED, request.data['stripeToken']
    assert_equal '3', request.data['months']
    assert_equal 'token=[FILTERED]&PayerID=[FILTERED]&page=2', request.query_string
    assert_equal({ '_notebook_session' => FILTERED }, request.cookies)
    assert_equal FILTERED, request.headers['Authorization']
    assert_equal 'test', request.headers['User-Agent']
  end

  test 'scrubs JSON bodies and drops bodies it cannot parse' do
    json = request_interface('/oauth/token', input: { grant_type: 'refresh_token', refresh_token: 'abc' }.to_json,
                                             headers: { 'CONTENT_TYPE' => 'application/json' })
    SentryEventScrubber.scrub_event(Struct.new(:request).new(json))
    assert_equal({ 'grant_type' => 'refresh_token', 'refresh_token' => FILTERED }, JSON.parse(json.data))

    raw = request_interface('/somewhere', input: 'token=abc&cut-off', headers: { 'CONTENT_TYPE' => 'text/plain' })
    SentryEventScrubber.scrub_event(Struct.new(:request).new(raw))
    assert_equal FILTERED, raw.data
  end

  test 'scrubs span params and breadcrumb paths' do
    spans = [{ op: 'view.process_action.action_controller',
               data: { params: { 'code' => 'abc', 'id' => '1' }, path: '/redeem?code=abc' } }]
    SentryEventScrubber.scrub_event(Struct.new(:spans).new(spans))
    assert_equal({ 'code' => FILTERED, 'id' => '1' }, spans.first[:data][:params])
    assert_equal '/redeem?code=[FILTERED]', spans.first[:data][:path]

    crumb = Sentry::Breadcrumb.new(category: 'process_action.action_controller',
                                   data: { path: '/users/password/edit?reset_password_token=abc' })
    SentryEventScrubber.scrub_breadcrumb(crumb)
    assert_equal '/users/password/edit?reset_password_token=[FILTERED]', crumb.data[:path]
  end
end
