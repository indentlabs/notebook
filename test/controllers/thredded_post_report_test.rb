require 'test_helper'

# Reporting a forum post from the topic page. This used to come from our fork
# of Thredded and now lives in config/initializers/thredded_post_reports.rb.
class ThreddedPostReportTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @author = users(:one)
    @reader = users(:two)
    @author.update_columns(created_at: 2.days.ago)
    @messageboard = Thredded::Messageboard.create!(name: 'General')

    form = Thredded::TopicForm.new(title: 'Hello there', content: 'First post', user: @author, messageboard: @messageboard)
    assert form.save, form.errors.full_messages.to_sentence
    @topic = form.topic.reload
    @reply = @topic.posts.create!(content: 'A reply', user: @author, messageboard: @messageboard)
    @reply.update_columns(moderation_state: Thredded::Post.moderation_states['approved'])
  end

  test "signed-in members see a report button that sends the post back to moderation" do
    sign_in @reader

    get thredded.messageboard_topic_path(@messageboard, @topic)
    assert_response :success
    assert_select "a[href='#{thredded.report_post_path(@reply)}']"

    post thredded.report_post_path(@reply), headers: { 'HTTP_REFERER' => thredded.messageboard_topic_path(@messageboard, @topic) }

    assert_redirected_to thredded.messageboard_topic_path(@messageboard, @topic)
    assert_equal 'This post has been reported to moderation for review.', flash[:notice]
    assert @reply.reload.pending_moderation?
  end

  test "reporting answers JSON requests too" do
    sign_in @reader

    post thredded.report_post_path(@reply), as: :json

    assert_equal({ 'reported' => true }, response.parsed_body)
    assert @reply.reload.pending_moderation?
  end

  test "signed-out visitors can't report posts" do
    get thredded.messageboard_topic_path(@messageboard, @topic)
    assert_select "a[href='#{thredded.report_post_path(@reply)}']", count: 0

    post thredded.report_post_path(@reply)

    assert_response :forbidden
    assert @reply.reload.approved?
  end
end
