# Gives existing rows their uuid and first sync_version the first time they're pulled, so the
# migration that added those columns didn't have to rewrite every row (see Syncable).
module SyncBackfill
  BATCH = 5_000

  module_function

  # Fills in every row of `relation` that doesn't have a version yet
  def fill!(relation)
    loop do
      base = relation.unscope(:order, :limit, :select)
      # Rows bumped with update_all (SyncVersion.bump_all!) before their first pull have a version but no uuid
      ids  = base.where(sync_version: nil).or(base.where(uuid: nil)).limit(BATCH).pluck(:id)
      break if ids.empty?

      fill_ids!(relation.klass, ids)
      break if ids.size < BATCH
    end
  end

  def fill_ids!(klass, ids)
    missing = klass.unscoped.where(id: ids).where('sync_version IS NULL OR uuid IS NULL')

    if SyncVersion.postgres?
      SyncVersion.ensure_sequence!
      missing.update_all(
        "sync_version = COALESCE(sync_version, #{SyncVersion.sql_next}), " \
        "uuid = COALESCE(uuid, md5(random()::text || clock_timestamp()::text || id::text)::uuid::text)"
      )
    else
      missing.pluck(:id, :uuid, :sync_version).each do |id, uuid, version|
        klass.unscoped.where(id: id).update_all(uuid: uuid || SecureRandom.uuid, sync_version: version || SyncVersion.next)
      end
    end
  end

  # { id => uuid } for rows referenced by synced rows (a page's universe, a value's field...),
  # filling in any that don't have one yet
  def uuids_for(klass, ids)
    ids = ids.compact.uniq
    return {} if ids.empty?

    missing = klass.unscoped.where(id: ids, uuid: nil).pluck(:id)
    fill_ids!(klass, missing) if missing.any?
    klass.unscoped.where(id: ids).pluck(:id, :uuid).to_h
  end
end
