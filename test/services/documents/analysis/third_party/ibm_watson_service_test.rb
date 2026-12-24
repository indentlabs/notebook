require 'test_helper'
require 'webmock/minitest'
require 'ibm_watson' # only loaded in worker processes

class Documents::Analysis::ThirdParty::IbmWatsonServiceTest < ActiveSupport::TestCase
  setup do
    @original_key = ENV['WATSON_API_KEY']
    ENV['WATSON_API_KEY'] = 'test-key'

    stub_request(:post, %r{\Ahttps://iam\.cloud\.ibm\.com/identity/token}).to_return(
      status: 200,
      headers: { 'Content-Type' => 'application/json' },
      body: { access_token: JWT.encode({ iat: Time.now.to_i, exp: 1.hour.from_now.to_i }, 'secret', 'HS256'),
              expires_in: 3600, expiration: 1.hour.from_now.to_i }.to_json
    )
    stub_request(:post, %r{/v1/analyze}).to_return(
      status: 200, headers: { 'Content-Type' => 'application/json' }, body: '{"language":"en"}'
    )
  end

  teardown { ENV['WATSON_API_KEY'] = @original_key }

  test "asks IBM not to keep or learn from anything we send" do
    client = Documents::Analysis::ThirdParty::IbmWatsonService.new_client

    2.times { client.analyze(html: '<p>Once upon a time</p>', features: { sentiment: {} }) }

    assert_requested :post, %r{/v1/analyze}, times: 2,
                     headers: { 'X-Watson-Learning-Opt-Out' => 'true' }
  end
end
