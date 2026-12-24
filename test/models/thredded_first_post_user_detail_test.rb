require 'test_helper'

# A member's very first forum topic creates their forum user detail. The
# topic's first post has to use that same record: on Rails 8.1 a post holding
# its own unsaved copy raised "cannot update a new record" when Rails bumped
# the copy's post counter, so first-time posters couldn't start a topic.
class ThreddedFirstPostUserDetailTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    Thredded::UserDetail.where(user_id: @user.id).delete_all
    @messageboard = Thredded::Messageboard.create!(name: 'General')
  end

  test "a first-time poster can start a topic, and their counts are right" do
    form = Thredded::TopicForm.new(title: 'Hello there', content: 'First post', user: @user, messageboard: @messageboard)

    assert form.save, form.errors.full_messages.to_sentence

    detail = Thredded::UserDetail.find_by!(user_id: @user.id)
    assert_equal 1, Thredded::UserDetail.where(user_id: @user.id).count
    assert_equal detail, form.post.user_detail
    assert_equal 1, detail.topics_count
    assert_equal 1, detail.posts_count
  end

  test "replies from a member with no user detail yet work too" do
    other = users(:two)
    form = Thredded::TopicForm.new(title: 'Hello there', content: 'First post', user: other, messageboard: @messageboard)
    assert form.save

    reply = form.topic.posts.create!(content: 'A reply', user: @user, messageboard: @messageboard)

    assert reply.user_detail.persisted?
    assert_equal 1, reply.user_detail.reload.posts_count
  end
end
