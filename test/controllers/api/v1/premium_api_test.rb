require 'test_helper'
require 'minitest/mock'

# Premium from the mobile app: status and Premium codes
class Api::V1::PremiumApiTest < ActionDispatch::IntegrationTest
  setup do
    Rack::Attack.reset!
    @user = users(:one)
    @user.update_columns(selected_billing_plan_id: 1)
    @user.promotions.destroy_all
    @code = page_unlock_promo_codes(:one) # one use, Creature + Flora, 1 day
    @mobile_client = Doorkeeper::Application.create!(
      name: 'Notebook.ai app', uid: 'notebook-mobile-test', redirect_uri: 'notebookai://oauth/callback',
      scopes: 'read write', confidential: false, first_party: true
    )
    @token = token_for(@user, @mobile_client)
  end

  def token_for(user, app)
    Doorkeeper::AccessToken.create!(application: app, resource_owner_id: user.id, scopes: 'read write', expires_in: 1.hour).plaintext_token
  end

  def headers(token = @token)
    { 'Authorization' => "Bearer #{token}", 'Accept' => 'application/json' }
  end

  def json
    JSON.parse(response.body)
  end

  test 'a free account has no Premium' do
    get '/api/v1/premium', headers: headers
    assert_response :success
    assert_equal false, json['premium']
    assert_nil json['source']
    assert_empty json['codes']
  end

  test 'a subscription shows its plan' do
    @user.update_columns(selected_billing_plan_id: BillingPlan::PREMIUM_IDS.first)
    BillingPlan.find_or_create_by!(id: BillingPlan::PREMIUM_IDS.first) { |p| p.name = 'Premium'; p.monthly_cents = 900 }

    get '/api/v1/premium', headers: headers
    assert_equal true, json['premium']
    assert_equal 'subscription', json['source']
    assert_equal 'Premium', json.dig('plan', 'name')
  end

  test 'redeeming a code turns on Premium, like the billing page' do
    assert_difference -> { @user.notifications.where(reference_code: 'premium-activation').count }, 1 do
      post '/api/v1/premium/redeem', params: { code: " #{@code.code} " }, headers: headers, as: :json
    end
    assert_response :success
    assert_equal true, json['premium']
    assert_equal 'code', json['source']
    assert_equal %w[Creature Flora], json.dig('redeemed', 'content_types').sort
    assert_equal [%w[Creature Flora]], json['codes'].map { |c| c['content_types'] }
    assert json['premium_until'].present?
    assert_equal 0, @code.reload.uses_remaining
  end

  test 'refusals carry the website message and a code' do
    post '/api/v1/premium/redeem', params: { code: 'NOPE' }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal 'invalid', json['code']
    assert_equal "This isn't a valid promo code.", json['error']

    @code.update!(uses_remaining: 0)
    post '/api/v1/premium/redeem', params: { code: @code.code }, headers: headers, as: :json
    assert_equal 'used_up', json['code']
  end

  test 'a code can be redeemed once per account' do
    @code.update!(uses_remaining: 3)
    post '/api/v1/premium/redeem', params: { code: @code.code }, headers: headers, as: :json
    post '/api/v1/premium/redeem', params: { code: @code.code }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal 'already_redeemed', json['code']
    assert_equal 2, @code.reload.uses_remaining
  end

  test 'third-party apps can read Premium but not redeem codes' do
    other = Doorkeeper::Application.create!(name: 'Other', uid: 'other-app', redirect_uri: 'https://example.com/cb', scopes: 'read write', confidential: true)
    token = token_for(@user, other)
    get '/api/v1/premium', headers: headers(token)
    assert_response :success
    post '/api/v1/premium/redeem', params: { code: @code.code }, headers: headers(token), as: :json
    assert_response :forbidden
    assert_equal 1, @code.reload.uses_remaining
  end

  test 'refresh asks RevenueCat and reports Play Premium' do
    ENV['REVENUECAT_SECRET_KEY'] = 'sk_test'
    payload = {
      'subscriber' => {
        'management_url' => 'https://play.google.com/store/account/subscriptions',
        'entitlements' => { 'premium' => { 'product_identifier' => 'premium_yearly', 'purchase_date' => 1.hour.ago.iso8601, 'expires_date' => 1.year.from_now.iso8601 } },
        'subscriptions' => { 'premium_yearly' => { 'store' => 'play_store', 'is_sandbox' => false } }
      }
    }
    RevenueCatService.stub(:fetch_subscriber, payload) do
      post '/api/v1/premium/refresh', headers: headers, as: :json
    end
    assert_response :success
    assert_equal true, json['premium']
    assert_equal 'store', json['source']
    assert_equal 'premium_yearly', json.dig('store', 'product_id')
    assert_equal 'https://play.google.com/store/account/subscriptions', json.dig('store', 'management_url')
  ensure
    ENV.delete('REVENUECAT_SECRET_KEY')
  end

  test 'refresh says so when the server has no store set up' do
    post '/api/v1/premium/refresh', headers: headers, as: :json
    assert_response :service_unavailable
    assert_equal 'store_not_configured', json['code']
  end
end
