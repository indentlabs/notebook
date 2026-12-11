require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class SubscriptionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  STRIPE_BASE = 'https://api.stripe.com/v1'.freeze

  def setup
    @starter_plan = BillingPlan.find_or_create_by!(stripe_plan_id: 'starter') do |plan|
      plan.name = 'Starter'
      plan.monthly_cents = 0
      plan.available = true
      plan.bonus_bandwidth_kb = 0
    end
    @premium_plan = BillingPlan.find_or_create_by!(stripe_plan_id: 'premium') do |plan|
      plan.name = 'Premium'
      plan.monthly_cents = 900
      plan.available = true
      plan.bonus_bandwidth_kb = 9_950_000
    end
    @annual_plan = BillingPlan.find_or_create_by!(stripe_plan_id: 'premium-annual') do |plan|
      plan.name = 'Premium (annual)'
      plan.monthly_cents = 700
      plan.available = true
      plan.bonus_bandwidth_kb = 9_950_000
    end

    @user = users(:one)
    @user.update!(stripe_customer_id: 'cus_test')
    sign_in @user

    stub_request(:get, "#{STRIPE_BASE}/customers/cus_test")
      .to_return(status: 200, body: { id: 'cus_test' }.to_json)
    stub_request(:get, "#{STRIPE_BASE}/customers/cus_test/payment_methods")
      .with(query: { type: 'card' })
      .to_return(status: 200, body: { object: 'list', data: [{ id: 'pm_123', object: 'payment_method' }] }.to_json)
  end

  test "a declined card leaves the user's existing plan, bandwidth and subscriptions untouched" do
    @user.update!(selected_billing_plan_id: @premium_plan.id, upload_bandwidth_kb: 10_000_000)
    @user.subscriptions.create!(
      billing_plan: @premium_plan,
      start_date:   1.day.ago,
      end_date:     10.years.from_now
    )

    declined = lambda do |*|
      raise Stripe::CardError.new('Your card was declined.', 'number')
    end

    SubscriptionService.stub(:add_subscription, declined) do
      post change_subscription_path('premium-annual')
    end

    @user.reload
    assert_equal @premium_plan.id, @user.selected_billing_plan_id,
      'the declined card should not have downgraded the user'
    assert_equal 10_000_000, @user.upload_bandwidth_kb,
      'the declined card should not have stripped the premium bandwidth bonus'
    assert_equal [@premium_plan.id], @user.active_subscriptions.map(&:billing_plan_id),
      'the local premium subscription should still be active'
    assert_redirected_to payment_info_path(plan: 'premium-annual')
  end

  test "plan changes are accepted over POST" do
    @user.update!(selected_billing_plan_id: @premium_plan.id)

    post change_subscription_path('starter')

    assert_redirected_to subscription_path
    assert_equal @starter_plan.id, @user.reload.selected_billing_plan_id
  end

  test "following an old plan change link shows a confirmation page and changes nothing" do
    @user.update!(selected_billing_plan_id: @premium_plan.id)
    WebMock.reset_executed_requests!

    get '/my/billing/to/starter'

    assert_response :success
    assert_select "form[action=?][method=post] [type=submit]", change_subscription_path('starter')
    assert_equal @premium_plan.id, @user.reload.selected_billing_plan_id
    assert_not_requested :any, /api\.stripe\.com/
  end

  test "an unknown plan is a 404" do
    assert_raises(ActiveRecord::RecordNotFound) { get '/my/billing/to/not-a-plan' }

    sign_in @user # the error above ends the test sign-in
    assert_raises(ActiveRecord::RecordNotFound) { post '/my/billing/to/not-a-plan' }
  end

  test "following an old card removal link shows a confirmation page and removes nothing" do
    WebMock.reset_executed_requests!

    get '/my/billing/payment_method/delete'

    assert_response :success
    assert_select "form[action=?] input[name=_method][value=delete]", delete_payment_method_path
    assert_not_requested :any, /api\.stripe\.com/
  end

  test "card removal is accepted over DELETE" do
    detach = stub_request(:post, "#{STRIPE_BASE}/payment_methods/pm_123/detach")
      .to_return(status: 200, body: { id: 'pm_123', object: 'payment_method' }.to_json)

    SubscriptionService.stub(:billable_stripe_subscriptions, []) do
      delete delete_payment_method_path
    end

    assert_requested detach
    assert_redirected_to billing_history_path
  end

  test "the plan page submits plan changes with forms" do
    get subscription_path

    assert_response :success
    %w[premium premium-annual].each do |plan_id|
      assert_select "form[action=?][method=post] button", change_subscription_path(plan_id)
      assert_select "a[href=?]", change_subscription_path(plan_id), count: 0
      assert_select "form[action=?][data-plan-confirm=?]", change_subscription_path(plan_id), plan_id
    end
    assert_select "#plan-confirm-modal.hidden"
  end

  # Every form on the plan page that changes the plan, as [action, data-plan-confirm].
  def plan_change_forms
    css_select('form').map { |f| [f['action'], f['data-plan-confirm']] }
      .select { |action, _| action.to_s.start_with?('/my/billing/to/') }
  end

  def plan_confirmation_texts
    JSON.parse(response.body[/const confirmations = (\{.*?\});/, 1])
  end

  test "every plan change button asks for confirmation first, for starter and premium users" do
    BillingPlan.find_or_create_by!(stripe_plan_id: 'premium-trio') do |plan|
      plan.name = 'Premium (3-month bundle)'
      plan.monthly_cents = 800
      plan.available = true
      plan.bonus_bandwidth_kb = 9_950_000
    end

    get subscription_path
    starter_forms = plan_change_forms
    assert_equal %w[premium premium-annual premium-trio], starter_forms.map { |action, _| action.split('/').last }.uniq.sort

    # The plan page reads the plan from active subscriptions. (selected_billing_plan_id
    # 2 means "free for life" there, which the test database may hand to Premium.)
    @user.subscriptions.create!(billing_plan: @premium_plan, start_date: 1.day.ago, end_date: 10.years.from_now)
    get subscription_path
    premium_forms = plan_change_forms
    assert_includes premium_forms.map(&:first), change_subscription_path('starter')

    (starter_forms + premium_forms).each do |action, confirm_key|
      assert_equal action.split('/').last, confirm_key, "#{action} would submit without the confirmation box"
      assert plan_confirmation_texts[confirm_key], "no confirmation text for #{confirm_key}"
    end
  end

  test "the confirmation box quotes each plan's price" do
    get subscription_path
    texts = plan_confirmation_texts

    { 'premium' => [900, 1], 'premium-trio' => [800, 3], 'premium-annual' => [700, 12] }.each do |plan_id, (monthly_cents, months)|
      price = "$#{monthly_cents * months / 100}"
      assert_includes texts[plan_id].join(' '), "#{price} ", "#{plan_id} should be quoted at #{price}"
    end
    assert_match(/free plan/, texts['starter'].join(' '))
  end

  test "switching to a paid plan with no card on file asks for a card and changes nothing" do
    stub_request(:get, "#{STRIPE_BASE}/customers/cus_test/payment_methods")
      .with(query: { type: 'card' })
      .to_return(status: 200, body: { object: 'list', data: [] }.to_json)

    post change_subscription_path('premium')

    assert_redirected_to payment_info_path(plan: 'premium')
    assert_equal @user.selected_billing_plan_id, @user.reload.selected_billing_plan_id
    assert_empty @user.active_subscriptions
  end

  test "the confirmation page for the plan you're on has no switch button" do
    @user.update!(selected_billing_plan_id: @premium_plan.id)
    @user.subscriptions.create!(billing_plan: @premium_plan, start_date: 1.day.ago, end_date: 10.years.from_now)

    get '/my/billing/to/premium'

    assert_response :success
    assert_select "form[action=?]", change_subscription_path('premium'), count: 0
  end

  # The test environment turns off the authenticity token check; turn it back on
  # to show that plan changes and card removal can't be sent from another site.
  def with_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  test "plan changes and card removal without the page's form token do nothing" do
    @user.update!(selected_billing_plan_id: @premium_plan.id)
    detach = stub_request(:post, "#{STRIPE_BASE}/payment_methods/pm_123/detach")
      .to_return(status: 200, body: { id: 'pm_123', object: 'payment_method' }.to_json)

    with_forgery_protection do
      post change_subscription_path('starter')
      delete delete_payment_method_path
    end

    assert_equal @premium_plan.id, @user.reload.selected_billing_plan_id
    assert_not_requested detach
  end

  test "the confirmation page's own form token is accepted" do
    @user.update!(selected_billing_plan_id: @premium_plan.id)

    with_forgery_protection do
      get '/my/billing/to/starter'
      token = css_select("form[action='#{change_subscription_path('starter')}'] input[name=authenticity_token]").first['value']
      post change_subscription_path('starter'), params: { authenticity_token: token }
    end

    assert_redirected_to subscription_path
    assert_equal @starter_plan.id, @user.reload.selected_billing_plan_id
  end
end
