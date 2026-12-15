# The world the browser tests (test/browser) click through. Run with
#
#   RAILS_ENV=test DATABASE_URL=sqlite3:db/browser_test.sqlite3 bin/rails runner test/browser/seed.rb
#
# (bin/browser_tests does this for you.) It writes tmp/browser_seed.json, which
# tells the specs where everything is and how to sign in.
#
# Everything a writer types is filled with the characters that break pages when
# they end up inside JavaScript or HTML attributes: quotes, apostrophes,
# backslashes, markup and template syntax. Each string starts with a plain word
# the specs can search for. If page text is ever run instead of shown, the
# markup sets window.__pageTextRan, and the specs fail on that.

require 'json'

class BrowserSeed
  PASSWORD = 'browser-test-password'.freeze

  # "Zephyr" => Zephyr "Ace" O'Brien \ <b>bold</b> ...
  def self.tricky(word)
    %(#{word} "Ace" O'Brien \\ C:\\new <b>bold</b> </script><img src=data:x onerror=window.__pageTextRan=1> ${1+1} {{ 2+2 }} &amp;)
  end

  def tricky(word)
    self.class.tricky(word)
  end

  def build!
    plan = BillingPlan.find_or_create_by!(stripe_plan_id: 'premium') do |p|
      p.name = 'Premium'
      p.monthly_cents = 900
      p.available = true
      p.bonus_bandwidth_kb = 0
    end

    user = User.create!(
      name:      tricky('Writer'),
      email:     'browser-writer@example.com',
      username:  'browser-writer',
      password:  PASSWORD,
      time_zone: 'UTC',
      # A Stripe customer is made at sign up otherwise, which tests can't reach.
      stripe_customer_id: 'cus_browser_writer',
      selected_billing_plan_id: plan.id,
      upload_bandwidth_kb: 100_000,
      created_at: 1.month.ago
    )
    user.update_columns(confirmed_at: 1.month.ago) if User.column_names.include?('confirmed_at')
    # Changelog entries record who made a change (see HasChangelog).
    Current.user = user

    universe  = Universe.create!(user: user, name: tricky('Galaxy'), description: tricky('Described'), privacy: 'public')
    character = Character.create!(user: user, universe: universe, name: tricky('Zephyr'), privacy: 'public')
    plain     = Character.create!(user: user, universe: universe, name: 'Plain Bob', privacy: 'public')
    location  = Location.create!(user: user, universe: universe, name: tricky('Harbor'), privacy: 'public')
    item      = Item.create!(user: user, universe: universe, name: tricky('Lantern'), privacy: 'public')

    [character, location, item, universe].each do |page|
      PageTag.create!(user: user, page: page, tag: tricky('Villain'), slug: 'villain')
    end

    # The default template, plus a category and field the writer named.
    Character.create_default_attribute_categories(user)
    category = AttributeCategory.create!(user: user, entity_type: 'character', name: 'browser_secrets',
                                         label: tricky('Secrets'), icon: 'lock', position: 0)
    field    = AttributeField.create!(user: user, attribute_category: category, name: 'browser_motive',
                                      label: tricky('Motive'), field_type: 'text_area', position: 0)
    motive = Attribute.create!(user: user, attribute_field: field, entity_type: 'Character', entity_id: character.id,
                               value: 'First draft', privacy: 'public')
    # An edit, so the character's changelog has an entry. (The item's stays empty.)
    motive.update!(value: tricky('Revenge'))
    # A second category with the same label: switching must still tell them apart.
    twin = AttributeCategory.create!(user: user, entity_type: 'character', name: 'browser_secrets_twin',
                                     label: tricky('Secrets'), icon: 'lock', position: 1)
    twin_field = AttributeField.create!(user: user, attribute_category: twin, name: 'browser_twin_field',
                                        label: 'Twin field', field_type: 'text_area', position: 0)
    Attribute.create!(user: user, attribute_field: twin_field, entity_type: 'Character', entity_id: character.id,
                      value: 'Twin value', privacy: 'public')

    timeline = Timeline.create!(user: user, universe: universe, name: tricky('Saga'), subtitle: tricky('Subtitle'),
                                description: tricky('Overview'), notes: tricky('Notes'), privacy: 'public')
    PageTag.create!(user: user, page: timeline, tag: tricky('Epic'), slug: 'epic')
    timeline.timeline_events.destroy_all # new timelines start with a placeholder event
    events = %w[Dawn Dusk].each_with_index.map do |word, i|
      TimelineEvent.create!(timeline: timeline, title: tricky(word), time_label: tricky("Year#{i}"),
                            description: tricky("#{word}Story"), notes: tricky("#{word}Notes"), position: i + 1)
    end
    PageTag.create!(user: user, page: events.first, tag: tricky('Battle'), slug: 'battle')
    TimelineEventEntity.create!(timeline_event: events.first, entity: character)

    folder   = Folder.create!(user: user, title: tricky('Drafts'), context: 'Document')
    document = Document.create!(user: user, universe: universe, folder: folder, title: tricky('Chapter'),
                                body: "<p>#{ERB::Util.html_escape(tricky('Body'))}</p>", privacy: 'public')
    book     = Book.create!(user: user, universe: universe, name: tricky('Tome'), privacy: 'public')
    BookDocument.create!(book: book, document: document, position: 1)
    WritingGoal.create!(user: user, title: tricky('Goal'), target_word_count: 1000,
                        start_date: Date.current - 7, end_date: Date.current + 7)

    {
      email: user.email,
      password: PASSWORD,
      username: user.username,
      ids: {
        universe: universe.id, character: character.id, plain_character: plain.id,
        location: location.id, item: item.id, timeline: timeline.id,
        timeline_events: events.map(&:id), document: document.id, book: book.id,
        category: category.id, twin_category: twin.id, field: field.id
      }
    }
  end
end

seed = ActiveRecord::Base.transaction { BrowserSeed.new.build! }
path = Rails.root.join('tmp', 'browser_seed.json')
File.write(path, JSON.pretty_generate(seed))
puts "Browser test data written to #{path}"
