# Fetch one named example and a count per year and type. The archive doesn't
# need document bodies, writing history, or a full YearInReview for every year.
class YearReviewIndex
  Edition = Struct.new(:year, :counts, :examples, :photos) do
    def page_count
      counts.except(Universe, Document).values.sum
    end
  end

  def self.for(user)
    years = (user.created_at.year..Date.current.year).to_a.reverse
    editions = years.index_with { |year| Edition.new(year, {}, {}, []) }
    return [] if years.empty?

    # Use the same local midnight boundaries as the detail view on both databases.
    boundaries = years.map do |year|
      midnight = ApplicationRecord.connection.quote(Time.zone.local(year))
      "WHEN created_at >= #{midnight} THEN #{year}"
    end
    partition = "PARTITION BY CASE #{boundaries.join(' ')} END"
    range = Time.zone.local(years.last)...Time.zone.local(years.first + 1)
    types = Rails.application.config.content_types[:all]
    [*types, Document].each do |type|
      title = type == Document ? 'title' : 'name'
      ranked = type.where(user_id: user.id, created_at: range).reorder(nil)
                   .select(:created_at, title, "COUNT(*) OVER (#{partition}) AS total",
                           "ROW_NUMBER() OVER (#{partition} ORDER BY created_at, id) AS position_in_year")
      type.unscoped.from(ranked, :samples).where('position_in_year = 1')
          .pluck(:created_at, title, :total).each do |date, name, total|
        edition = editions.fetch(date.in_time_zone.year)
        edition.counts[type] = total
        edition.examples[type] = name.presence || "Untitled #{type.model_name.human.downcase}"
      end
    end

    uploads = user.image_uploads.where(content_type: types.map(&:name)).where.not(src_file_name: [nil, ''])
    editions.each_value do |edition|
      start = Time.zone.local(edition.year)
      photos = uploads.where(created_at: start...start.next_year).order(:created_at, :id)
                      .limit(60).preload(:content).select { |photo| photo.content&.user_id == user.id }
      edition.photos = YearInReview.select_covers(photos)
    end
    editions.values
  end
end
