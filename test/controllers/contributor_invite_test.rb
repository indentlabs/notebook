require 'test_helper'

class ContributorInviteTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  SECRET = 'SECRETNAME'

  setup do
    @owner    = users(:one)
    @universe = Universe.create!(user: @owner, name: 'Private universe', privacy: 'private')
    @secret   = Character.create!(user: @owner, universe: @universe, name: SECRET, privacy: 'private')
    @invite   = Contributor.create!(universe: @universe, email: 'invitee@example.com')
  end

  def new_user(email)
    User.create!(email: email, password: 'password', password_confirmation: 'password')
  end

  test "an account using a pending invite's address gets no access from it" do
    claimer = new_user('someone@example.com')
    claimer.update_columns(email: 'invitee@example.com')
    sign_in claimer

    assert_not_includes claimer.contributable_universe_ids, @universe.id
    get character_path(@secret)
    assert_not_includes response.body, SECRET
    assert_nil @invite.reload.user_id
  end

  test "signing up with a pending invite's address doesn't accept it" do
    post user_registration_path, params: { user: { email: 'invitee@example.com', password: 'password', password_confirmation: 'password' } }

    assert User.exists?(email: 'invitee@example.com')
    assert_nil @invite.reload.user_id
  end

  test "the invite link lets a signed-in user accept it" do
    invitee = new_user('invitee-account@example.com')
    sign_in invitee

    get contributor_invite_path(token: @invite.invite_token)
    assert_response :success
    assert_includes response.body, @universe.name

    post accept_contributor_invite_path(token: @invite.invite_token)
    assert_redirected_to universe_path(@universe)
    assert_equal invitee.id, @invite.reload.user_id
    assert_includes User.find(invitee.id).contributable_universe_ids, @universe.id
  end

  test "the invite link sends signed-out visitors to sign in and back" do
    get contributor_invite_path(token: @invite.invite_token)
    assert_redirected_to new_user_session_path

    sign_in new_user('invitee-account@example.com')
    get contributor_invite_path(token: @invite.invite_token)
    assert_response :success
  end

  test "an invite link only works once" do
    token = @invite.invite_token
    sign_in new_user('first@example.com')
    post accept_contributor_invite_path(token: token)

    second = new_user('second@example.com')
    sign_in second
    post accept_contributor_invite_path(token: token)

    assert_redirected_to root_path
    assert_not_includes User.find(second.id).contributable_universe_ids, @universe.id
  end

  test "tampered, expired or missing tokens are refused" do
    sign_in new_user('someone@example.com')

    other = Contributor.create!(universe: @universe, email: 'other@example.com')
    forged = @invite.invite_token.sub(/\A[^-]+/) { |data| Base64.strict_encode64(Marshal.dump([other.id, 'other@example.com'])) }

    [forged, 'nonsense', ''].each do |token|
      post accept_contributor_invite_path(token: token)
      assert_redirected_to root_path
    end
    get contributor_invite_path
    assert_redirected_to root_path

    token = @invite.invite_token
    travel Contributor::INVITE_TOKEN_EXPIRY + 1.day do
      post accept_contributor_invite_path(token: token)
      assert_redirected_to root_path
    end

    assert_nil @invite.reload.user_id
    assert_nil other.reload.user_id
  end

  test "only the owner can resend a pending invite" do
    sign_in users(:two)
    post resend_contributor_invite_path(@invite)
    assert_redirected_to universe_path(@universe)

    sign_in @owner
    post resend_contributor_invite_path(@invite)
    assert_redirected_to edit_universe_path(@universe, anchor: 'contributors')
  end

  test "inviting an address with an account adds that account" do
    existing = new_user('existing@example.com')
    ContributorService.invite_contributor_to_universe(universe: @universe, email: 'Existing@example.com')

    assert_includes User.find(existing.id).contributable_universe_ids, @universe.id
  end

  test "the invite email links to the invite" do
    mail = CollaborationMailer.contributor_invitation(@owner, @invite.email, @universe, @invite.invite_token)

    assert_includes mail.text_part.body.to_s, 'universe_invite?token='
  end

  test "someone new can open the link, sign up, and come back to accept it" do
    token = @invite.invite_token
    get contributor_invite_path(token: token)
    assert_redirected_to new_user_session_path

    post user_registration_path, params: { user: { email: 'brand-new@example.com', password: 'password', password_confirmation: 'password' } }
    assert_redirected_to contributor_invite_path(token: token)

    follow_redirect!
    assert_response :success
    post accept_contributor_invite_path(token: token)

    newcomer = User.find_by!(email: 'brand-new@example.com')
    assert_equal newcomer.id, @invite.reload.user_id
    get character_path(@secret)
    assert_includes response.body, SECRET
  end

  test "a link stops working when its invite is removed or readdressed" do
    sign_in new_user('someone@example.com')

    readdressed = Contributor.create!(universe: @universe, email: 'first-address@example.com')
    token = readdressed.invite_token
    readdressed.update!(email: 'second-address@example.com')
    post accept_contributor_invite_path(token: token)
    assert_redirected_to root_path
    assert_nil readdressed.reload.user_id

    token = @invite.invite_token
    @invite.destroy!
    post accept_contributor_invite_path(token: token)
    assert_redirected_to root_path
  end
end
