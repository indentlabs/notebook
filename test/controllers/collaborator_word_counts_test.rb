require 'test_helper'

# Words written on someone else's page in a shared universe belong to the person who wrote them.
class CollaboratorWordCountsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    @owner = User.create!(email: 'owner@example.com', password: 'password123', time_zone: 'UTC')
    @collaborator = User.create!(email: 'collaborator@example.com', password: 'password123', time_zone: 'Tokyo')
    @universe = Universe.create!(user: @owner, name: 'Shared', privacy: 'private')
    Contributor.create!(universe: @universe, user: @collaborator, email: @collaborator.email)

    @page = Character.create!(user: @owner, name: 'Aria', universe: @universe)
    category = AttributeCategory.create!(user: @owner, name: 'overview', label: 'Overview', entity_type: 'character')
    @backstory = AttributeField.create!(user: @owner, attribute_category: category, label: 'Backstory', name: 'backstory', field_type: 'text_area')
    @role = AttributeField.create!(user: @owner, attribute_category: category, label: 'Role', name: 'role', field_type: 'text_area')
  end

  def write(user, field, text)
    sign_in user
    patch "/internal/text_field_update/#{field.id}",
          params: { entity: { entity_type: 'Character', entity_id: @page.id }, field: { value: text } }, as: :json
    assert_response :success
    perform_enqueued_jobs
    sign_out user
  end

  def words_today(user)
    WordCountUpdate.words_written_on_date(user, user.current_date_in_time_zone)
  end

  test "a collaborator's words on the owner's page are the collaborator's" do
    write(@collaborator, @backstory, 'Raised by wolves in the frozen north')

    assert_equal 7, words_today(@collaborator)
    assert_equal 0, words_today(@owner)
  end

  test "the owner and a collaborator writing on the same page the same day each get their own words" do
    write(@owner, @role, 'The reluctant hero')
    write(@collaborator, @backstory, 'Raised by wolves in the frozen north')
    write(@owner, @role, 'The reluctant hero of the story')

    assert_equal 6, words_today(@owner)
    assert_equal 7, words_today(@collaborator)
  end

  test "a collaborator's words count on the collaborator's own date" do
    # 8pm on Dec 6 in UTC, already Dec 7 in Tokyo
    travel_to Time.utc(2026, 12, 6, 20, 0) do
      write(@collaborator, @backstory, 'Raised by wolves')
    end

    assert_equal 3, WordCountUpdate.words_written_on_date(@collaborator, Date.new(2026, 12, 7))
    assert_equal 0, WordCountUpdate.words_written_on_date(@collaborator, Date.new(2026, 12, 6))
  end

  test "the owner's next edit doesn't take credit for what a collaborator wrote" do
    write(@owner, @role, 'The hero')
    travel 1.day do
      write(@collaborator, @backstory, 'Raised by wolves in the frozen north')
    end
    travel 2.days do
      write(@owner, @role, 'The hero, mostly')

      assert_equal 1, words_today(@owner)
      assert_equal 3, WordCountUpdate.words_written_in_range(@owner, (Date.current - 7.days)..Date.current)
    end
  end

  test "a collaborator's words on a shared timeline are the collaborator's" do
    timeline = Timeline.create!(user: @owner, name: 'History', universe: @universe)
    event = timeline.timeline_events.create!(title: 'The war', description: 'It was long.')
    perform_enqueued_jobs

    sign_in @collaborator
    patch timeline_event_path(event), params: { timeline_event: { description: 'It was long, and nobody won.' } }, as: :json
    perform_enqueued_jobs

    assert_equal 3, words_today(@collaborator)
    assert_equal 5, words_today(@owner) # creating the event, which the owner did here
  end
end
