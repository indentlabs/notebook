require 'test_helper'

# Premium from Google Play through RevenueCat (docs/mobile_sync.md, "Premium")
class RevenueCatServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    @user.update_columns(selected_billing_plan_id: 1, upload_bandwidth_kb: 50_000)
    @user.promotions.destroy_all
  end

  def subscriber(expires: 1.month.from_now, sandbox: false, unsubscribed: nil, grace: nil, entitlement: 'premium')
    {
      'subscriber' => {
        'management_url' => 'https://play.google.com/store/account/subscriptions',
        'entitlements' => {
          entitlement => {
            'product_identifier' => 'premium_monthly',
            'purchase_date' => 1.day.ago.iso8601,
            'expires_date' => expires&.iso8601,
            'grace_period_expires_date' => grace&.iso8601
          }
        },
        'subscriptions' => {
          'premium_monthly' => {
            'store' => 'play_store',
            'is_sandbox' => sandbox,
            'unsubscribe_detected_at' => unsubscribed,
            'billing_issues_detected_at' => nil
          }
        }
      }
    }
  end

  test 'an active Play subscription turns on Premium, upload space and a notification' do
    assert_difference -> { @user.notifications.where(reference_code: 'premium-activation').count }, 1 do
      RevenueCatService.apply(@user, subscriber)
    end

    @user.reload
    assert @user.on_premium_plan?
    assert ExtendedContentAuthorizer.creatable_by?(@user)
    assert PermissionService.user_has_fewer_owned_universes_than_plan_limit?(user: @user)
    row = @user.store_subscriptions.first
    assert_equal 'play_store', row.store
    assert_equal 'premium_monthly', row.product_id
    assert row.will_renew
    assert_operator @user.upload_bandwidth_kb, :>, 9_000_000
    assert_enqueued_with(job: PremiumDowngradeJob, args: [@user.id])
  end

  test 'syncing again changes nothing twice' do
    RevenueCatService.apply(@user, subscriber)
    assert_no_difference -> { @user.notifications.count } do
      RevenueCatService.apply(@user, subscriber(unsubscribed: Time.current.iso8601))
    end
    assert_equal 1, @user.store_subscriptions.count
    refute @user.store_subscriptions.first.will_renew
  end

  test 'an expired entitlement ends Premium, and a grace period keeps it' do
    RevenueCatService.apply(@user, subscriber(expires: 1.day.ago))
    refute @user.reload.on_premium_plan?

    RevenueCatService.apply(@user, subscriber(expires: 1.day.ago, grace: 2.days.from_now))
    assert @user.reload.on_premium_plan?
  end

  test 'an entitlement that is gone removes the row' do
    RevenueCatService.apply(@user, subscriber)
    RevenueCatService.apply(@user, { 'subscriber' => { 'entitlements' => {}, 'subscriptions' => {} } })
    assert_empty @user.store_subscriptions.reload
    refute @user.reload.on_premium_plan?
  end

  test 'test purchases only count when sandbox is allowed' do
    RevenueCatService.apply(@user, subscriber(sandbox: true))
    refute @user.reload.on_premium_plan?

    ENV['REVENUECAT_ALLOW_SANDBOX'] = '1'
    RevenueCatService.apply(@user, subscriber(sandbox: true))
    assert @user.reload.on_premium_plan?
  ensure
    ENV.delete('REVENUECAT_ALLOW_SANDBOX')
  end

  test 'the downgrade job waits while the store subscription runs' do
    RevenueCatService.apply(@user, subscriber)
    @user.update_columns(upload_bandwidth_kb: 9_000_000)
    clear_enqueued_jobs
    PremiumDowngradeJob.perform_now(@user.id)
    assert_equal 9_000_000, @user.reload.upload_bandwidth_kb
    assert_enqueued_jobs 1, only: PremiumDowngradeJob
  end

  test 'webhook events name users by numeric app user ids only' do
    other = users(:two)
    event = { 'app_user_id' => '$RCAnonymousID:abc', 'aliases' => [@user.id.to_s], 'transferred_to' => [other.id.to_s] }
    assert_equal [@user.id, other.id].sort, RevenueCatService.users_for_event(event).map(&:id).sort
  end
end
