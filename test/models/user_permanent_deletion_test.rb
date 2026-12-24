require 'test_helper'

# Permanently deleting an account (paranoia's really_destroy!) has to work
# whether or not the member ever used the forums.
class UserPermanentDeletionTest < ActiveSupport::TestCase
  test "a member who never used the forums can be permanently deleted" do
    user = users(:one)
    Thredded::UserDetail.where(user_id: user.id).delete_all

    assert_nothing_raised { user.really_destroy! }

    assert_not User.with_deleted.exists?(user.id)
    assert_not Thredded::UserDetail.exists?(user_id: user.id)
  end

  test "a member with forum posts can be permanently deleted, and their forum profile goes too" do
    user = users(:one)
    messageboard = Thredded::Messageboard.create!(name: 'General')
    form = Thredded::TopicForm.new(title: 'Hello there', content: 'First post', user: user, messageboard: messageboard)
    assert form.save

    assert_nothing_raised { user.reload.really_destroy! }

    assert_not User.with_deleted.exists?(user.id)
    assert_not Thredded::UserDetail.exists?(user_id: user.id)
    assert_nil form.topic.reload.user_id
  end
end
