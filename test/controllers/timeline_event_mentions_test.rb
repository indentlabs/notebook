require 'test_helper'

# Event descriptions can @-link pages, stored as [[Character-12]] tokens like
# other text. Readers see a link to each page they can read, and only the page's
# type for pages they can't.
class TimelineEventMentionsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  SECRET = 'SECRETPAGENAME'

  setup do
    @writer   = users(:one)
    @other    = users(:two)
    @timeline = Timeline.create!(name: 'Saga', user: @writer, privacy: 'public')
    @event    = @timeline.timeline_events.first
  end

  test "a mention in an event's description shows as a link to the page" do
    hero = Character.create!(user: @writer, name: 'Zephyr', privacy: 'public')
    @event.update!(description: "<b>Then</b> [[Character-#{hero.id}]] arrives")

    get timeline_path(@timeline)

    assert_response :success
    assert_select 'a.content_link', text: 'Zephyr'
    assert_not_includes response.body, "[[Character-#{hero.id}]]"
    # The rest of the text is still escaped
    assert_includes response.body, '&lt;b&gt;Then&lt;/b&gt;'
  end

  test "a mention of a page the reader can't read shows only its type" do
    secret = Character.create!(user: @writer, name: SECRET, privacy: 'private')
    @event.update!(description: "Meet [[Character-#{secret.id}]]")

    sign_in @other
    get timeline_path(@timeline)

    assert_response :success
    assert_not_includes response.body, SECRET
    assert_includes response.body, 'Private character'
  end

  test "the editor lets writers @-link pages in event descriptions" do
    Character.create!(user: @writer, name: 'Zephyr', privacy: 'private')

    sign_in @writer
    get edit_timeline_path(@timeline)

    assert_response :success
    assert_select "[x-data='contentLinking()'] textarea.js-can-mention-pages[name='timeline_event[description]']"
    assert_includes response.body, 'window.notebookLinkables'
  end
end
