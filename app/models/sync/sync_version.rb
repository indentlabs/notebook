# A global, ever-increasing change counter for offline sync. Every synced row records the
# counter value from its latest insert, update or soft delete, so a device can pull
# "everything after version N" across all tables with one cursor.
#
# Production uses a Postgres sequence. SQLite (development and tests) uses an in-process
# counter seeded from the clock, which is monotonic within a process and across restarts.
module SyncVersion
  SEQUENCE = 'sync_version_seq'.freeze

  @mutex = Mutex.new
  @last  = 0

  module_function

  def next
    if postgres?
      ensure_sequence!
      connection.select_value("SELECT nextval('#{SEQUENCE}')").to_i
    else
      @mutex.synchronize { @last = [@last + 1, (Time.now.to_r * 1_000_000).to_i].max }
    end
  end

  # SQL that gives each updated row its own new version, for update_all
  def sql_next
    postgres? ? "nextval('#{SEQUENCE}')" : nil
  end

  # Gives every row in `relation` a new version (e.g. siblings that acts_as_list renumbered
  # with update_all, which skips callbacks).
  def bump_all!(relation)
    if postgres?
      ensure_sequence!
      relation.unscope(:order).update_all("sync_version = #{sql_next}")
    else
      relation.unscope(:order).pluck(:id).each do |id|
        relation.klass.unscoped.where(id: id).update_all(sync_version: self.next)
      end
    end
  end

  def postgres?
    connection.adapter_name.downcase.include?('postg')
  end

  def connection
    ActiveRecord::Base.connection
  end

  # The migration creates the sequence; this covers databases built with db:schema:load,
  # which doesn't know about sequences.
  def ensure_sequence!
    return if @sequence_ensured

    if connection.select_value("SELECT to_regclass('#{SEQUENCE}')::text").nil?
      connection.execute("CREATE SEQUENCE IF NOT EXISTS #{SEQUENCE}")
    end
    # A sequence made inside a transaction disappears if it rolls back, so only remember it
    # once it's there for good
    @sequence_ensured = true unless connection.transaction_open?
  end
end
