require 'test_helper'

class UserEmailChangeTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "a pending new address and its confirmation token are always saved together" do
    @user.update!(email: 'first@example.com')
    assert_equal 'first@example.com', @user.reload.unconfirmed_email

    # Two settings saves that started from the same copy of the account.
    one = User.find(@user.id)
    two = User.find(@user.id)

    one.update!(email: 'second@example.com')
    two.update!(email: 'first@example.com')

    @user.reload
    assert_equal 'first@example.com', @user.unconfirmed_email
    assert_equal two.confirmation_token, @user.confirmation_token

    # The token that went to second@ no longer confirms anything.
    assert User.confirm_by_token(one.confirmation_token).errors.any?

    # The one that went to first@ confirms first@.
    User.confirm_by_token(two.confirmation_token)
    assert_equal 'first@example.com', @user.reload.email
    assert_nil @user.unconfirmed_email
  end
end
