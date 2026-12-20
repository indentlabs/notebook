# Premium bought through an app store (Google Play, later the App Store), as RevenueCat reports
# it. One row per person and entitlement, refreshed from RevenueCat's API after every purchase
# event (see docs/mobile_sync.md, "Premium").
class CreateStoreSubscriptions < ActiveRecord::Migration[6.1]
  def change
    create_table :store_subscriptions do |t|
      t.references :user, null: false
      t.string     :entitlement, null: false
      t.string     :store
      t.string     :product_id
      t.datetime   :purchased_at
      t.datetime   :expires_at
      t.datetime   :grace_period_expires_at
      t.boolean    :will_renew, null: false, default: true
      t.boolean    :billing_issue, null: false, default: false
      t.boolean    :sandbox, null: false, default: false
      t.string     :management_url
      t.datetime   :synced_at
      t.timestamps
    end
    add_index :store_subscriptions, [:user_id, :entitlement], unique: true
  end
end
