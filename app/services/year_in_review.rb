class YearInReview
  attr_reader :constellation, :charts, :universes, :pages, :documents, :photos, :upload_count, :collections,
              :published, :accepted, :topics, :posts, :shares, :words, :previous_words

  def initialize(user, year)
    start = Time.zone.local(year)
    range = start...start.next_year
    @charts = ReviewCharts.new(user, year)
    @words = charts.history.fetch(year)
    @previous_words = charts.history[year - 1]

    types = Rails.application.config.content_types[:all_non_universe]
    @universes = Universe.where(user_id: user.id, created_at: range).order(:created_at).to_a
    @pages = {}
    @constellation = ReviewConstellation.new
    types.each do |type|
      scope = type.where(user_id: user.id, created_at: range)
      rows = scope.order(:created_at, :id).pluck(:id, :name, :created_at, :universe_id)
      next if rows.empty?

      @pages[type] = rows.size
      charts.add_pages(type, rows)
      @constellation.add_pages(type, rows)
    end
    @constellation.build(user)
    @user = user
    @range = range
    @documents = user.documents.where(created_at: range).order(:created_at)
                     .select(:id, :title, :privacy, :created_at, 'LENGTH(body) AS body_length').to_a
    uploads = user.image_uploads.where(created_at: range)
    @upload_count = uploads.count
    charts.add_activity(@universes, @documents, uploads)
    # Only display photos attached to the writer's own pages, even in shared worlds.
    @photos = uploads.where(content_type: [Universe, *types].map(&:name))
                     .where.not(src_file_name: [nil, '']).order(:created_at, :id)
                     .limit(60).preload(:content).select { |photo| photo.content&.user_id == user.id }
    @collections = user.page_collections.where(created_at: range).to_a
    @accepted = user.page_collection_submissions.joins(:page_collection)
                    .where(accepted_at: range).where.not(page_collections: { user_id: user.id })
    @published = PageCollection.where(id: @accepted.select(:page_collection_id)).to_a
    @topics = Thredded::Topic.where(user_id: user.id, created_at: range).count
    @posts = Thredded::Post.where(user_id: user.id, created_at: range).count
    @shares = user.content_page_shares.where(created_at: range).count
  end

  def highlights
    @highlights ||= charts.highlights
  end

  def cover_photos
    self.class.select_covers(photos)
  end

  def self.select_covers(photos)
    worlds, others = photos.partition { |photo| photo.content_type == 'Universe' }
    (worlds + others).uniq { |photo| [photo.content_type, photo.content_id] }.first(2)
  end

  def first_creation
    [universes.first, documents.first, *charts.examples.values.map(&:first)].compact.min_by(&:created_at)
  end

  # One short sample per month. Never load the body of a locked document.
  def excerpts
    ids = documents.reject(&:password_protected?).group_by { |doc| doc.created_at.month }
                   .values.map do |docs|
      written = docs.select { |doc| doc.body_length.to_i.positive? }
      titled = written.select { |doc| doc.title.present? && doc.title != 'Untitled document' }
      (titled.presence || written).max_by(&:body_length)&.id
    end.compact
    @user.documents.where(id: ids).where("privacy IS NULL OR privacy != ?", 'password')
         .order(:created_at).pluck(:id, Arel.sql('SUBSTR(body, 1, 2000)')).to_h
  end
end
