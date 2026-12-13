require "test_helper"
require Rails.root.join("db/migrate/20261210190000_add_unique_index_to_promotions")

class AddUniqueIndexToPromotionsTest < ActiveSupport::TestCase
  INDEX = 'index_promotions_on_code_user_and_content_type'.freeze

  setup do
    @code  = page_unlock_promo_codes(:one)
    @other = page_unlock_promo_codes(:two)
    # Start from the schema before the migration: no unique index yet.
    ActiveRecord::Migration.suppress_messages do
      ActiveRecord::Migration.remove_index :promotions, name: INDEX
    end
  end

  teardown do
    unless ActiveRecord::Base.connection.index_exists?(:promotions, nil, name: INDEX)
      ActiveRecord::Migration.suppress_messages do
        ActiveRecord::Migration.add_index :promotions, AddUniqueIndexToPromotions::INDEX_COLUMNS, unique: true, name: INDEX
      end
    end
  end

  def promotion(user, code, type, expires_at)
    Promotion.create!(user: user, page_unlock_promo_code: code, content_type: type, expires_at: expires_at)
  end

  def migrate
    AddUniqueIndexToPromotions.new.tap { |m| m.verbose = false }.migrate(:up)
  end

  test "keeps the latest-expiring copy of each duplicate and leaves everything else alone" do
    one, two = users(:one), users(:two)
    early  = promotion(one, @code, 'Creature', 2.days.from_now)
    latest = promotion(one, @code, 'Creature', 9.days.from_now)
    middle = promotion(one, @code, 'Creature', 5.days.from_now)
    flora  = promotion(one, @code, 'Flora', 2.days.from_now)
    other_user = promotion(two, @code, 'Creature', 1.day.from_now)
    other_code = promotion(one, @other, 'Creature', 1.day.from_now)

    migrate

    assert_equal [latest.id], Promotion.where(user: one, page_unlock_promo_code: @code, content_type: 'Creature').pluck(:id)
    refute Promotion.exists?(early.id)
    refute Promotion.exists?(middle.id)
    [flora, other_user, other_code].each { |kept| assert Promotion.exists?(kept.id) }
    assert ActiveRecord::Base.connection.index_exists?(:promotions, AddUniqueIndexToPromotions::INDEX_COLUMNS, unique: true, name: INDEX)
  end

  test "a promotion with no expiry counts as expiring first" do
    never = promotion(users(:one), @code, 'Creature', nil)
    dated = promotion(users(:one), @code, 'Creature', 3.days.from_now)

    migrate

    assert Promotion.exists?(dated.id)
    refute Promotion.exists?(never.id)
  end
end
