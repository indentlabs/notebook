# Referrals earn their upload space once, when the new account confirms its email address, and
# credited_at records that (see Referral). Also adds the indexes that referral lookups never had.
class TrackCreditedReferrals < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  def up
    add_column :referrals, :credited_at, :datetime unless column_exists?(:referrals, :credited_at)

    remove_invalid_referrals

    add_index :referrals, :referred_id, unique: true, **index_options unless index_exists?(:referrals, :referred_id)
    add_index :referrals, :referrer_id, **index_options unless index_exists?(:referrals, :referrer_id)
    add_index :referral_codes, :code, **index_options unless index_exists?(:referral_codes, :code)

    # Everyone who already joined counts, including accounts deleted since, except the ones that
    # haven't confirmed their email address yet. Those are credited when they do.
    execute <<~SQL
      UPDATE referrals SET credited_at = created_at
      WHERE credited_at IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM users WHERE users.id = referrals.referred_id AND users.confirmed_at IS NULL
        )
    SQL
  end

  def down
    remove_index :referral_codes, :code
    remove_index :referrals, :referrer_id
    remove_index :referrals, :referred_id
    remove_column :referrals, :credited_at
  end

  private

  # An account has one referrer, and it can't be itself. Where it was recorded more than once,
  # the first one stays.
  def remove_invalid_referrals
    execute 'DELETE FROM referrals WHERE referrer_id = referred_id'
    execute <<~SQL
      DELETE FROM referrals
      WHERE referred_id IS NOT NULL
        AND id NOT IN (SELECT MIN(id) FROM referrals WHERE referred_id IS NOT NULL GROUP BY referred_id)
    SQL
  end

  def index_options
    connection.adapter_name =~ /postg/i ? { algorithm: :concurrently } : {}
  end
end
