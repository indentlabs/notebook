# Syncs page galleries with the mobile app: the `images` collection (see docs/mobile_sync.md).
# An image row is an upload (ImageUpload) or a saved Basil image (BasilCommission) on a page,
# document or timeline. Files come in through POST /api/v1/images; the row's details (order,
# covers, framing, notes, privacy) sync through pull and push like any other row.
module SyncImages
  module_function

  # Derivative URLs a device gets for each image: [name, ContentImage method, arguments]
  URLS = [
    [:square_sm, :preset_url, [:square, { size: :small }]],
    [:square,    :preset_url, [:square]],
    [:card,      :preset_url, [:card]],
    [:banner_sm, :preset_url, [:banner, { size: :small }]],
    [:banner,    :preset_url, [:banner]],
    [:social,    :preset_url, [:social]],
    [:large,     :url,        [:large]],
    [:xlarge,    :url,        [:xlarge]],
    [:original,  :original_url, []]
  ].freeze

  # Every upload and saved Basil image on +owners+ (a relation of one owner class), deleted
  # Basil images included so devices see them go.
  def sources_for(owners)
    type = owners.klass.name
    [
      ImageUpload.where(content_type: type, content_id: owners.select(:id)),
      BasilCommission.with_deleted.where(entity_type: type, entity_id: owners.select(:id)).where.not(saved_at: nil)
    ]
  end

  def serialize(images)
    return [] if images.empty?

    owner_uuids = images.group_by(&:sync_owner_type).each_with_object({}) do |(type, group), map|
      klass = SyncableImage.owner_class(type)
      next unless klass

      SyncBackfill.uuids_for(klass, group.map(&:sync_owner_id)).each { |id, uuid| map[[type, id]] = uuid }
    end

    images.map { |image| row(image, owner_uuid: owner_uuids[[image.sync_owner_type, image.sync_owner_id]]) }
  end

  def row(record, owner_uuid:)
    image = ContentImage.wrap(record)
    basil = record.is_a?(BasilCommission)

    {
      uuid:       record.uuid,
      id:         record.id,
      kind:       basil ? 'basil' : 'upload',
      owner_type: record.sync_owner_type,
      owner_uuid: owner_uuid,
      owner_id:   record.sync_owner_id,
      user_id:    record.user_id,
      position:   record.position,
      pinned:     record.pinned ? true : false,
      cover_for:  record.cover_for,
      focal_x:    record.focal_x.to_f,
      focal_y:    record.focal_y.to_f,
      crops:      record.crops,
      notes:      record.notes,
      privacy:    image.privacy,
      width:      record.width,
      height:     record.height,
      byte_size:  image.attached? ? image.byte_size : nil,
      urls:       image.attached? ? urls_for(image) : {},
      # When the shape files were last cut to the framing; before that, urls for the shapes are
      # null (or cut to older framing) and the device draws the shape from xlarge itself.
      framed_at:  record.crops_generated_at,
      created_at: record.created_at,
      updated_at: record.updated_at,
      deleted_at: basil ? record.deleted_at : nil,
      version:    record.sync_version
    }
  end

  def urls_for(image)
    URLS.each_with_object({}) do |(name, method, args), urls|
      positional = args.reject { |arg| arg.is_a?(Hash) }
      options    = args.detect { |arg| arg.is_a?(Hash) } || {}
      urls[name] = absolute(image.public_send(method, *positional, **options))
    rescue StandardError => e
      Rails.logger.warn("SyncImages: #{name} URL failed for #{image.dom_id}: #{e.class}: #{e.message}")
      urls[name] = nil
    end
  end

  # Paperclip on S3 gives full URLs; local storage and ActiveStorage give paths
  def absolute(url)
    return nil if url.blank?
    return url unless url.start_with?('/') && !url.start_with?('//')

    base = Current.request_base_url.presence
    base ? "#{base.chomp('/')}#{url}" : url
  end

  # Every image on +owner+, for bumping versions after writes that skip callbacks
  def gallery_relations(owner)
    return [] if owner.nil?

    [
      ImageUpload.where(content_type: owner.class.name, content_id: owner.id),
      BasilCommission.where(entity_type: owner.class.name, entity_id: owner.id)
    ]
  end

  # Gives every image on +owner+ a new version. Cover changes and reordering write with
  # update_column / update_all (to avoid lock contention), which skips Syncable's callbacks.
  def bump_gallery!(owner)
    gallery_relations(owner).each { |relation| SyncVersion.bump_all!(relation) }
  end

  # Moves +record+ to 1-based +position+ in its page's gallery, uploads and Basil images
  # together in the order the website shows them, and renumbers the rest 1..n.
  def move!(record, position)
    owner   = record.sync_owner
    ordered = ContentImage.gallery_for(owner, viewer: owner.user).map(&:record)
    ordered.reject! { |other| other.class == record.class && other.id == record.id }
    ordered.insert((position.to_i - 1).clamp(0, ordered.size), record)

    ordered.each_with_index do |image, index|
      image.class.unscoped.where(id: image.id).update_all(position: index + 1) if image.position != index + 1
    end
    bump_gallery!(owner)
  end

  # Applies a crops patch from a device: shapes listed are set (null removes the shape's crop),
  # shapes not listed keep what they have, so crops made on two devices both survive.
  def merged_crops(record, patch)
    crops = record.crops.dup
    patch.to_h.each do |shape, rect|
      rect.blank? ? crops.delete(shape.to_s) : crops[shape.to_s] = rect.to_h
    end
    crops
  end
end
