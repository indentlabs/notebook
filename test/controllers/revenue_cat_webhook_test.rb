require 'test_helper'
require 'minitest/mock'

class RevenueCatWebhookTest < ActionDispatch::IntegrationTest
  setup do
    ENV['REVENUECAT_WEBHOOK_AUTH'] = 'Bearer hook-secret'
    @user = users(:one)
  end

  teardown do
    ENV.delete('REVENUECAT_WEBHOOK_AUTH')
  end

  def post_event(auth)
    post '/webhooks/revenuecat',
         params: { event: { type: 'INITIAL_PURCHASE', app_user_id: @user.id.to_s, id: 'evt1' } },
         headers: { 'Authorization' => auth }, as: :json
  end

  test 'a webhook with the right header refreshes the user from RevenueCat' do
    synced = []
    RevenueCatService.stub(:sync, ->(user) { synced << user.id }) do
      post_event 'Bearer hook-secret'
    end
    assert_response :ok
    assert_equal [@user.id], synced
  end

  test 'a webhook without the header is refused' do
    RevenueCatService.stub(:sync, ->(_user) { flunk 'should not sync' }) do
      post_event 'Bearer wrong'
    end
    assert_response :unauthorized
  end

  test 'RevenueCat being down asks for a retry' do
    RevenueCatService.stub(:sync, ->(_user) { raise RevenueCatService::ApiFailure, 'down' }) do
      post_event 'Bearer hook-secret'
    end
    assert_response :service_unavailable
  end
end
