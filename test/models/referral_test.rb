require 'test_helper'
require 'minitest/mock'

class ReferralTest < ActiveSupport::TestCase
  setup do
    Referral.delete_all
    @referrer = new_user('referrer')
  end

  def new_user(name)
    User.create!(name: name, email: "#{name}@example.com", password: 'password')
  end

  def refer(user)
    Referral.record(user, @referrer.referral_code.code)
  end

  def space(user = @referrer)
    user.reload.upload_bandwidth_kb
  end

  test "a referral earns its referrer 100MB once the new account confirms its email" do
    friend = new_user('friend')
    before = space

    referral = refer(friend)
    assert_nil referral.credited_at
    assert_equal before, space

    friend.reload.confirm
    assert referral.reload.credited_at
    assert_equal before + 100_000, space

    # Confirming a changed address later, or paying for Premium, doesn't earn it again
    friend.update!(email: 'friend.new@example.com')
    friend.confirm
    referral.credit!
    assert_equal before + 100_000, space
  end

  test "an account that's already confirmed is credited as soon as it's recorded" do
    friend = new_user('friend')
    friend.confirm
    before = space

    assert refer(friend).credited_at
    assert_equal before + 100_000, space
  end

  test "crediting from two stale copies of a referral pays once" do
    referral = refer(new_user('friend'))
    copy     = Referral.find(referral.id)
    before   = space

    referral.credit!
    copy.credit!
    assert_equal before + 100_000, space
  end

  test "rewards stop at the 100th credited referral" do
    now = Time.current
    Referral.insert_all((1..99).map { |i| { referrer_id: @referrer.id, referred_id: 50_000 + i, credited_at: now, created_at: now, updated_at: now } })
    before = space

    refer(new_user('hundredth')).credit!
    assert_equal before + 100_000, space

    refer(new_user('hundredandfirst')).credit!
    assert_equal before + 100_000, space
    assert_equal 101, @referrer.referrals.credited.count
    assert_equal 10_000_000, @referrer.referral_bonus_kb
  end

  test "an account has one referrer, and it can't be itself" do
    friend = new_user('friend')
    assert refer(friend)
    assert_nil Referral.record(friend, new_user('another').referral_code.code)
    assert_nil refer(@referrer)
    assert_nil Referral.record(new_user('nocode'), 'not-a-code')
    assert_nil Referral.record(new_user('blankcode'), nil)
    assert_equal 1, Referral.count
    assert_raises(ActiveRecord::RecordNotUnique) do
      Referral.transaction(requires_new: true) { Referral.create!(referrer: @referrer, referree: friend) }
    end
  end

  test "a code whose owner deleted their account records nothing" do
    code = @referrer.referral_code.code
    @referrer.update_column(:deleted_at, Time.current)
    assert_nil Referral.record(new_user('friend'), code)
  end

  test "upload allowances count credited referrals only" do
    @referrer.update_columns(selected_billing_plan_id: nil)
    refer(new_user('confirmed')).credit!
    refer(new_user('unconfirmed'))

    BillingPlan.stub(:find, BillingPlan.new(bonus_bandwidth_kb: 9_950_000)) do
      assert_equal 150_000, SubscriptionService.recalculate_bandwidth_for(@referrer)
    end
    assert_equal 150_000, PremiumDowngradeJob.free_allowance_kb_for(@referrer)
  end
end
