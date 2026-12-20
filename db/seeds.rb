# ruby encoding: utf-8

def random_name
  name = ''
  12.times { name << ('a'..'z').to_a.sample }
  name.capitalize
end

def random_text
  (['']*10).map { |_| random_name }.join
end

# Every container boot runs this (docker-entrypoint.sh), so everything here
# must be safe to run again: find what's already there instead of creating
# a second copy.
#
# Users are soft-deleted, so look among deleted ones too: creating the same
# email again would fail, and a failing seed stops the container booting.
#
# Seeded accounts count as confirmed, so they can post and publish like any
# existing account, and nobody is emailed a confirmation link.
def seed_user(email:, name:, password:)
  User.with_deleted.find_by(email: email) ||
    User.new(name: name, email: email, password: password).tap(&:skip_confirmation!).tap(&:save!)
end

# The account script/smoke_check.rb signs in as (see docs/release_safety.md).
# It owns a little of each core kind of page so the signed-in crawl has real
# pages to visit. An existing account keeps its password.
tester = seed_user(name: 'Test Test', email: 'test.test@test.test', password: 'testtest')

tester_universe = Universe.find_or_create_by!(name: 'Test Universe', user: tester) do |universe|
  universe.privacy     = 'private'
  universe.description = 'Used by script/smoke_check.rb to check pages after a deploy.'
end
Character.find_or_create_by!(name: 'Test Character', user: tester, universe: tester_universe)
Location.find_or_create_by!(name: 'Test Location', user: tester, universe: tester_universe)
Item.find_or_create_by!(name: 'Test Item', user: tester, universe: tester_universe)
Document.find_or_create_by!(title: 'Test Document', user: tester) do |document|
  document.universe = tester_universe
  document.body     = '<p>Test Character walked into Test Location, carrying Test Item.</p>'
end
Timeline.find_or_create_by!(name: 'Test Timeline', user: tester) do |timeline|
  timeline.universe = tester_universe
end

# Demo authors and their public worlds, for development and staging only:
# their passwords are in this public repository.
unless Rails.env.production?
  tolkien = seed_user(name: 'JRRTolkien', email: 'tolkien@example.com', password: 'speakfriend')

  middleearth = Universe.find_or_create_by!(name: 'Middle-Earth', user: tolkien) do |universe|
    universe.privacy = 'public'
  end

  Character.find_or_create_by!(name: 'Frodo Baggins', user: tolkien, universe: middleearth) do |character|
    character.age = '50'
  end
  Item.find_or_create_by!(name: 'Sting', user: tolkien, universe: middleearth)
  Location.find_or_create_by!(name: 'The Shire', user: tolkien, universe: middleearth)

  rowling = seed_user(name: 'JKRowling', email: 'rowling@example.com', password: 'Alohomora')

  hp_universe = Universe.find_or_create_by!(name: 'The Harry Potter Universe', user: rowling) do |universe|
    universe.privacy = 'public'
  end

  ['Harry Potter', 'Hermione Granger', 'Ron Weasley', 'Albus Dumbledore', 'Lord Voldemort'].each do |character_name|
    Character.find_or_create_by!(name: character_name, user: rowling, universe: hp_universe)
  end

  ['Hogwarts', 'Diagon Alley', 'The Burrow', 'Hogsmeade'].each do |location_name|
    Location.find_or_create_by!(name: location_name, user: rowling, universe: hp_universe)
  end

  ['Elder Wand', 'Invisibility Cloak', 'Resurrection Stone'].each do |item_name|
    Item.find_or_create_by!(name: item_name, user: rowling, universe: hp_universe)
  end
end

if ENV.fetch('DATA', '').upcase == 'LOTS'
  puts "Creating lots o' data"

  10.times do
    puts "Creating universes"
    5.times do
      Universe.create!(
        user: tester,
        name: random_name,
        description: random_text,
        history: random_text,
        notes: random_text,
        laws_of_physics: random_text,
        magic_system: random_text,
        technologies: random_text
      )
    end

    puts "Creating characters"
    5.times do
      Character.create!(
        user: tester,
        name: random_name,
        role: random_text,
        gender: random_text,
        age: random_text,
        height: random_text,
        weight: random_text,
        haircolor: random_text,
        hairstyle: random_text,
        facialhair: random_text,
        eyecolor: random_text,
        race: random_text,
        skintone: random_text,
        bodytype: random_text,
        mannerisms: random_text,
        birthday: random_text,
        birthplace: Location.all.sample,
        education: random_text,
        background: random_text,
        fave_color: random_text,
        fave_food: random_text,
        fave_possession: random_text,
        fave_weapon: random_text,
        fave_animal: random_text,
        notes: random_text,
        universe: Universe.all.sample,
        archetype: random_text,
        aliases: random_text,
        motivations: random_text,
        flaws: random_text,
        talents: random_text,
        hobbies: random_text,
        personality_type: random_text
      )
    end

    5.times do
      Location.create!(
        user: tester,
        name: random_text,
        type_of: random_text,
        description: random_text,
        population: random_text,
        language: random_text,
        currency: random_text,
        motto: random_text,
        capital: Location.all.sample,
        largest_city: Location.all.sample,
        # notable_cities: Location.all.sample,
        area: random_text,
        crops: random_text,
        located_at: random_text,
        established_year: random_text,
        notable_wars: random_text,
        notes: random_text,
        private_notes: random_text,
        universe: Universe.all.sample,
        laws: random_text,
        climate: random_text,
        founding_story: random_text,
        sports: random_text,
      )
    end
  end
  puts "All done!"

end
# Forum boards, so the app's Community tab has something to read on a fresh
# database (the test server). Only runs when there are no boards at all, so it
# never touches a site whose forums already exist. Board slugs match the
# website's links (ForumsLinkbuilderService).
if Thredded::Messageboard.none?
  forum = {
    'Community' => [
      ['Beginner\'s Lounge', 'beginner-s-lounge', 'New here? Say hi, ask anything and find your way around Notebook.ai.'],
      ['Help and feedback', 'help-and-feedback', 'Questions about Notebook.ai, bug reports and ideas for new features.'],
      ['Off-topic', 'off-topic', 'Everything else: books, games, music and what you\'re up to.'],
    ],
    'Worldbuilding' => [
      ['Characters', 'characters-board', 'Talk about building characters: personalities, backstories, relationships.'],
      ['Locations', 'locations', 'Cities, countries, landmarks and the places your stories happen.'],
      ['Items', 'items', 'Weapons, artifacts, heirlooms and everyday things with a story.'],
      ['Magic', 'magic', 'Magic systems, their rules and their costs.'],
      ['Religions', 'religions', 'Faiths, gods, rituals and the people who believe.'],
    ],
    'Roleplaying' => [
      ['Fantasy Tavern', 'fantasy-tavern', 'Pull up a chair: fantasy roleplays of every kind.'],
      ['Futuristic', 'futuristic', 'Sci-fi, cyberpunk and space roleplays.'],
      ['Realistic and modern', 'realistic-modern', 'Roleplays set in a world like ours.'],
    ],
  }
  forum.each_with_index do |(group_name, boards), group_position|
    group = Thredded::MessageboardGroup.find_or_create_by!(name: group_name) { |g| g.position = group_position + 1 }
    boards.each_with_index do |(name, slug, description), position|
      Thredded::Messageboard.create!(
        name: name, slug: slug, description: description,
        group: group, position: position + 1
      )
    end
  end

  # A welcome topic with a reply, so a topic can be opened and read.
  lounge = Thredded::Messageboard.find_by!(slug: 'beginner-s-lounge')
  helper = seed_user(name: 'Forum Helper', email: 'forum.helper@test.test', password: 'testtest')
  topic = Thredded::Topic.create!(
    messageboard: lounge, user: tester, last_user: helper,
    title: 'Welcome to the Notebook.ai forums!'
  )
  [
    [tester, "Hi everyone! This is the place to **introduce yourself** and ask questions.\n\nTell us what you're working on: a novel, a campaign, a world just for fun?"],
    [helper, "Welcome! I'm building a *floating island* setting. Happy to help anyone getting started.\n\n> Tell us what you're working on\n\nA fantasy series, three books planned. <spoiler>The island is falling.</spoiler>"],
  ].each do |author, content|
    Thredded::Post.create!(postable: topic, messageboard: lounge, user: author, content: content)
  end
  topic.update_columns(posts_count: 2, last_post_at: Time.current)
  lounge.update_columns(topics_count: 1, posts_count: 2, last_topic_id: topic.id)
end
