class ReviewCharts
  attr_reader :daily, :history, :progress, :examples, :months, :last_date

  def initialize(user, year)
    @user = user
    @year = year
    @start = Time.zone.local(year)
    @last_date = [Date.new(year, 12, 31), WordCountUpdate.date_for(user)].min
    @months = @last_date.month
    @daily = Hash.new { |hash, date| hash[date] = [0, 0, 0, 0] }
    @visits = Hash.new { |hash, key| hash[key] = Set.new }
    @by_world = Hash.new { |hash, id| hash[id] = Array.new(12, 0) }
    @examples = {}
    @progress = {}
    @history = (user.created_at.year..year).index_with do |y|
      if y >= year - 1
        @progress[y] = cumulative_words(y)
        @progress[y].last
      else
        WordCountUpdate.words_written_in_range(user, Date.new(y).all_year)
      end
    end
  end

  def add_pages(type, rows)
    @examples[type] = type.where(user_id: @user.id, id: rows.first(12).map(&:first)).order(:created_at, :id).to_a
    rows.each do |_, _, created, universe_id|
      @daily[created.to_date][1] += 1
      @by_world[universe_id][created.month - 1] += 1
    end
  end

  def add_activity(worlds, docs, uploads)
    (worlds + docs).each { |record| @daily[record.created_at.to_date][1] += 1 }
    uploads.pluck(:created_at).each { |at| @daily[at.to_date][2] += 1 }
    events = ContentChangeEvent.where(user_id: @user.id, created_at: @start...@start.next_year)
                               .where(action: %w[created updated]).pluck(:content_type, :content_id, :created_at)
    attributes = Attribute.where(id: events.filter_map { |type, id, _| id if type == 'Attribute' })
                          .pluck(:id, :entity_type, :entity_id).index_by(&:first)
    events.each do |type, id, at|
      if type == 'Attribute'
        next unless attributes[id]
        _, type, id = attributes[id]
      end
      next unless page_types.key?(type)

      @daily[at.to_date][3] += 1
      @visits[[type, id]] << at.to_date
    end
  end

  def writing_days
    @writing_days ||= daily.select { |date, values| date <= last_date && values.first.positive? }.keys.sort
  end

  def streak
    writing_days.chunk_while { |a, b| b == a.next_day }.max_by(&:length) || []
  end

  def growth
    # Use today's links to owned universes. Never show another author's private world name.
    names = Universe.where(user_id: @user.id, id: @by_world.keys.compact).pluck(:id, :name).to_h
    groups = @by_world.group_by { |id, _| names.key?(id) ? id : nil }
    series = groups.map do |id, entries|
      label = id ? names[id].presence || 'Untitled universe' : 'Other pages'
      [label, entries.map(&:last).transpose.map(&:sum)]
    end.sort_by { |_, counts| -counts.sum }
    if series.size > 5
      rest = series.drop(4).map(&:last).transpose.map(&:sum)
      series = series.take(4) + [['Remaining pages', rest]]
    end
    series.map do |label, counts|
      total = 0
      [label, counts.take(months).map { |count| total += count }]
    end
  end

  def revisited
    candidates = @visits.select { |_, dates| dates.size > 1 }.sort_by { |_, dates| -dates.size }
    records = {}
    candidates.group_by { |(type, _), _| type }.each do |type, entries|
      model = page_types[type]
      next unless model

      field = model == Document ? :title : :name
      model.where(user_id: @user.id, id: entries.map { |key, _| key.last }).select(:id, field).each do |page|
        records[[type, page.id]] = page
      end
    end
    candidates.filter_map { |key, days| [records[key], days.size] if records[key] }.take(5)
  end

  private

  def page_types
    @page_types ||= Rails.application.config.content_types_by_name.merge('Document' => Document)
  end

  # Clamp each entity only after netting its changes to date. Summing daily
  # positive totals would overstate the annual figure after revisions.
  def cumulative_words(year)
    rows = WordCountUpdate.daily_rows(@user, Date.new(year).all_year)
    totals = Hash.new(0)
    running = 0
    monthly = Array.new(12, 0)
    rows.each do |row|
      key = [row.entity_type, row.entity_id]
      if year == @year
        @daily[row.for_date][0] += row.counted_words
        @visits[key] << row.for_date unless row.is_manual_adjustment?
      end
      monthly[row.for_date.month - 1] += row.words_added if row.is_manual_adjustment?
    end
    by_month = rows.reject(&:is_manual_adjustment?).group_by { |row| row.for_date.month - 1 }
    monthly.each_index.map do |month|
      running += monthly[month]
      by_month.fetch(month, []).each do |row|
        key = [row.entity_type, row.entity_id]
        running -= [totals[key], 0].max
        totals[key] += row.words_added
        running += [totals[key], 0].max
      end
      running
    end.take(year == @year ? months : 12)
  end
end
