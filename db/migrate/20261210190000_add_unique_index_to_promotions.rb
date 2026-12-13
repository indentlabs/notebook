class AddUniqueIndexToPromotions < ActiveRecord::Migration[6.1]
  INDEX_COLUMNS = %i[page_unlock_promo_code_id user_id content_type].freeze

  def up
    remove_duplicate_promotions

    add_index :promotions, INDEX_COLUMNS,
              unique: true,
              name: 'index_promotions_on_code_user_and_content_type'
  end

  def down
    remove_index :promotions, name: 'index_promotions_on_code_user_and_content_type'
  end

  private

  # A user can hold one promotion per page type per code. Where earlier
  # redemptions left more than one, keep the row that expires last (so nobody
  # loses access time) and remove the rest.
  def remove_duplicate_promotions
    groups = select_rows(<<~SQL)
      SELECT page_unlock_promo_code_id, user_id, content_type
      FROM promotions
      WHERE page_unlock_promo_code_id IS NOT NULL
        AND user_id IS NOT NULL
        AND content_type IS NOT NULL
      GROUP BY page_unlock_promo_code_id, user_id, content_type
      HAVING COUNT(*) > 1
    SQL

    removed = 0
    groups.each do |code_id, user_id, content_type|
      ids = select_values(<<~SQL)
        SELECT id FROM promotions
        WHERE page_unlock_promo_code_id = #{quote(code_id)}
          AND user_id = #{quote(user_id)}
          AND content_type = #{quote(content_type)}
        ORDER BY expires_at IS NULL, expires_at DESC, id DESC
      SQL
      extra_ids = ids.drop(1)
      next if extra_ids.empty?

      execute("DELETE FROM promotions WHERE id IN (#{extra_ids.map { |i| quote(i) }.join(', ')})")
      removed += extra_ids.size
    end

    say "Removed #{removed} duplicate promotion rows across #{groups.size} groups"
  end
end
