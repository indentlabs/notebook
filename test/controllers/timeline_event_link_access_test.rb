require 'test_helper'

# Linking a page to a timeline event shows the page's name and image on the
# timeline, so writers can only link pages they can read, and readers only see
# the details of linked pages they can read themselves.
class TimelineEventLinkAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  SECRET = 'SECRETPAGENAME'

  setup do
    @other  = users(:one)
    @writer = users(:two)
    @timeline = Timeline.create!(name: 'My timeline', user: @writer, privacy: 'public')
    @event    = @timeline.timeline_events.first
  end

  def link(entity_type, entity_id)
    post "/plan/timeline_events/#{@event.id}/link", params: { entity_type: entity_type, entity_id: entity_id }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
  end

  test "writers can't link someone else's private page" do
    sign_in @writer
    secret = Character.create!(user: @other, name: SECRET, privacy: 'private')

    link('Character', secret.id)

    assert_response :forbidden
    assert_not_includes response.body, SECRET
    assert_not TimelineEventEntity.exists?(entity_type: 'Character', entity_id: secret.id)
  end

  test "writers can't link types that aren't pages" do
    sign_in @writer

    link('User', @other.id)

    assert_response :forbidden
    assert_not TimelineEventEntity.exists?(entity_type: 'User')
  end

  test "writers can link their own pages and public ones" do
    sign_in @writer
    mine   = Character.create!(user: @writer, name: 'Mine', privacy: 'private')
    public = Character.create!(user: @other, name: 'Someone public', privacy: 'public')

    link('Character', mine.id)
    assert_response :success
    assert_includes response.parsed_body['html'], 'Mine'

    link('Character', public.id)
    assert_response :success
    assert_includes response.parsed_body['html'], 'Someone public'

    assert_equal 2, @event.timeline_event_entities.count
  end

  test "readers of a public timeline only see linked pages they can read" do
    private_page = Character.create!(user: @writer, name: SECRET, privacy: 'private')
    public_page  = Character.create!(user: @writer, name: 'Public page', privacy: 'public')
    @event.timeline_event_entities.create!(entity: private_page)
    @event.timeline_event_entities.create!(entity: public_page)

    get timeline_path(@timeline)

    assert_response :success
    assert_not_includes response.body, SECRET
    assert_includes response.body, "Character ##{private_page.id}"
    assert_includes response.body, 'Public page'
  end

  test "owners still see their own linked private pages" do
    private_page = Character.create!(user: @writer, name: SECRET, privacy: 'private')
    @event.timeline_event_entities.create!(entity: private_page)
    sign_in @writer

    get timeline_path(@timeline)

    assert_response :success
    assert_includes response.body, SECRET
  end
end
