require 'test_helper'

class ApiTokensControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
  end

  test "requires sign-in" do
    get api_tokens_path

    assert_redirected_to new_user_session_path
  end

  test "lists active tokens without revealing them" do
    sign_in @user
    api_key = @user.api_keys.create!(name: 'Laptop')

    get api_tokens_path

    assert_response :success
    assert_includes response.body, 'Laptop'
    assert_includes response.body, api_key.token_hint
    refute_includes response.body, api_key.plaintext_token
  end

  test "creating a token shows it once" do
    sign_in @user

    assert_difference -> { @user.api_keys.active.count }, 1 do
      post api_tokens_path, params: { api_key: { name: 'Claude Code', write_access: '1' } }
    end

    api_key = @user.api_keys.order(:id).last
    assert_response :created
    assert_equal 'read write', api_key.scopes
    assert_select '#new-api-token-value' do |inputs|
      assert_equal api_key.token_digest, ApiKey.digest(inputs.first['value'])
    end

    get api_tokens_path
    assert_select '#new-api-token-value', count: 0
  end

  test "creating a token without write access makes it read-only" do
    sign_in @user
    post api_tokens_path, params: { api_key: { name: 'Reader', write_access: '0' } }

    assert_equal 'read', @user.api_keys.order(:id).last.scopes
  end

  test "a blank name is rejected" do
    sign_in @user

    assert_no_difference -> { ApiKey.count } do
      post api_tokens_path, params: { api_key: { name: '' } }
    end
    assert_response :unprocessable_entity
  end

  test "revoking a token" do
    sign_in @user
    api_key = @user.api_keys.create!(name: 'Old')

    delete api_token_path(api_key)

    assert_redirected_to api_tokens_path
    assert api_key.reload.revoked?
  end

  test "can't revoke someone else's token" do
    sign_in @user
    other = users(:two).api_keys.create!(name: 'Theirs')

    assert_raises(ActiveRecord::RecordNotFound) { delete api_token_path(other) }
    refute other.reload.revoked?
  end

  test "creating a token limited to some universes" do
    sign_in @user
    mine = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    theirs = Universe.create!(user: users(:two), name: 'Theirs', privacy: 'private')

    post api_tokens_path, params: { api_key: { name: 'Scoped', access: 'edit' },
                                    universe_mode: 'some', universe_ids: [mine.id, theirs.id], include_unassigned: '0' }

    api_key = @user.api_keys.order(:id).last
    assert_equal 'read write', api_key.scopes
    assert_equal mine.id.to_s, api_key.universe_scope
    assert_includes response.body, 'Eldoria'
  end

  test "new tokens are view only and cover everything by default" do
    sign_in @user
    post api_tokens_path, params: { api_key: { name: 'Plain' } }

    api_key = @user.api_keys.order(:id).last
    assert_equal 'read', api_key.scopes
    assert_nil api_key.universe_scope
  end

  test "shows each token's recent activity" do
    sign_in @user
    api_key = @user.api_keys.create!(name: 'Laptop')
    ApiActivity.create!(user: @user, api_key: api_key, action: 'update_page', subject_name: 'Mira Voss')

    get api_tokens_path

    assert_includes response.body, 'Edited'
    assert_includes response.body, 'Mira Voss'
  end

  test "shows each token's usage against the daily limits" do
    sign_in @user
    api_key = @user.api_keys.create!(name: 'Laptop')
    ApiUsageDay.create!(user: @user, api_key: api_key, connection_key: "key:#{api_key.id}", day: ApiUsageDay.today, requests: 42, writes: 3)

    get api_tokens_path

    assert_select '.api-usage', text: /Today: 42 of 10,000 requests,\s+3 of 1,000 changes/
    assert_select '#api-limits', text: /600 requests every 5 minutes/
  end
end
