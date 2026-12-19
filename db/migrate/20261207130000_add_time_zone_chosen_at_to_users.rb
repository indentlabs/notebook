# When a person picked their time zone themselves (in settings, or by switching to their device's
# zone when asked). Until then, their account follows the time zone of the device they write on.
class AddTimeZoneChosenAtToUsers < ActiveRecord::Migration[6.1]
  # Adding a nullable column rewrites nothing, but it does need a brief exclusive lock on a table that
  # nearly every request reads. Give up quickly rather than queue everything behind a long query.
  def up
    set_lock_timeout
    add_column :users, :time_zone_chosen_at, :datetime
  end

  def down
    set_lock_timeout
    remove_column :users, :time_zone_chosen_at
  end

  private

  def set_lock_timeout
    execute "SET LOCAL lock_timeout = '5s'" if connection.adapter_name == 'PostgreSQL'
  end
end
