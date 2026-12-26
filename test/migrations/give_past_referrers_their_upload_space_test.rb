require 'test_helper'
require Rails.root.join('db/migrate/20261223100100_give_past_referrers_their_upload_space')

class GivePastReferrersTheirUploadSpaceTest < ActiveSupport::TestCase
  setup { Referral.delete_all }

  def referrer(name, space:, plan: nil, credited: 2, uncredited: 0)
    @next_id = (@next_id || 90_000)
    user = User.create!(name: name, email: "#{name}@example.com", password: 'password')
    user.update_columns(upload_bandwidth_kb: space, selected_billing_plan_id: plan)
    (credited + uncredited).times do |i|
      Referral.insert_all([{ referrer_id: user.id, referred_id: @next_id += 1, credited_at: (Time.current if i < credited), created_at: Time.current, updated_at: Time.current }])
    end
    user
  end

  def run_migration
    ActiveRecord::Migration.suppress_messages { GivePastReferrersTheirUploadSpace.new.up }
  end

  test "raises only the space that's missing, and only once" do
    code = PageUnlockPromoCode.create!(code: 'CODE', page_types: %w[Creature], uses_remaining: 1, days_active: 30)
    unpaid     = referrer('unpaid', space: 50_000)
    paid_one   = referrer('paidone', space: 150_000)
    paid       = referrer('paid', space: 250_000, uncredited: 1)
    premium    = referrer('premium', space: 10_000_000, plan: 4)
    from_code  = referrer('fromcode', space: 10_200_000)
    Promotion.create!(user: from_code, page_unlock_promo_code: code, content_type: 'Creature', expires_at: 1.month.from_now)
    drifted    = referrer('drifted', space: -900_000)
    waiting    = referrer('waiting', space: 50_000, credited: 0, uncredited: 1)
    capped     = referrer('capped', space: 50_000, credited: 120)
    uploader   = referrer('uploader', space: 20_000)
    ImageUpload.insert_all([{ user_id: uploader.id, src_file_size: 30_000_000, created_at: Time.current, updated_at: Time.current }])

    expected = {
      unpaid => 250_000, paid_one => 250_000, paid => 250_000, premium => 10_200_000, from_code => 10_200_000,
      drifted => -700_000, waiting => 50_000, capped => 10_050_000, uploader => 220_000
    }

    2.times do
      run_migration
      expected.except(drifted).each { |user, space| assert_equal space, user.reload.upload_bandwidth_kb, user.name }
    end
  end
end
