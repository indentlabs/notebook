require 'test_helper'

class ApiKeyTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "stores only a digest and exposes the plaintext once" do
    api_key = @user.api_keys.create!(name: 'Laptop')

    assert api_key.plaintext_token.start_with?(ApiKey::TOKEN_PREFIX)
    assert_equal ApiKey.digest(api_key.plaintext_token), api_key.token_digest
    assert_equal api_key.plaintext_token.last(4), api_key.token_hint
    assert_nil ApiKey.find(api_key.id).plaintext_token
  end

  test "authenticates an active token and records its use" do
    api_key = @user.api_keys.create!(name: 'Laptop')

    assert_equal api_key, ApiKey.authenticate(api_key.plaintext_token)
    assert api_key.reload.last_used_at.present?
  end

  test "rejects revoked, unknown and malformed tokens" do
    api_key = @user.api_keys.create!(name: 'Laptop')
    token   = api_key.plaintext_token
    api_key.revoke!

    assert_nil ApiKey.authenticate(token)
    assert_nil ApiKey.authenticate("#{ApiKey::TOKEN_PREFIX}not-a-real-token")
    assert_nil ApiKey.authenticate('MyString')
    assert_nil ApiKey.authenticate(nil)
  end

  test "legacy plaintext keys no longer authenticate" do
    assert_nil User.from_api_key(api_keys(:one).key)
  end

  test "scopes are read by default and write implies read" do
    assert_equal 'read', @user.api_keys.create!(name: 'A').scopes
    assert_equal 'read write', @user.api_keys.create!(name: 'B', scopes: 'write').scopes
    assert_equal 'read', @user.api_keys.create!(name: 'C', scopes: 'admin').scopes
  end

  test "requires a name" do
    refute @user.api_keys.build(name: '').valid?
  end

  test "limits how many active tokens a user can have" do
    ApiKey::MAX_ACTIVE_PER_USER.times { |i| @user.api_keys.create!(name: "Token #{i}") }

    refute @user.api_keys.build(name: 'One too many').valid?

    @user.api_keys.active.first.revoke!
    assert @user.api_keys.build(name: 'Now there is room').valid?
  end
end
