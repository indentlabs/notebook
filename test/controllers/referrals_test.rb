require 'test_helper'

# Following a referral link through to signing up, and the Referrals page.
class ReferralsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    Referral.delete_all
    @referrer = User.create!(name: 'Rae Referrer', email: 'rae@example.com', password: 'password')
    @referrer.confirm
    @code     = @referrer.referral_code.code
  end

  def sign_up(name, **extra)
    post '/users', params: { user: { name: name, email: "#{name}@example.com", password: 'password', password_confirmation: 'password', **extra } }
    User.find_by!(email: "#{name}@example.com")
  end

  def assert_link_credits(path)
    reset!
    get path
    get '/users/sign_up' # not the path helper, which adds /forum after a forum page
    assert_includes response.body, @code, "#{path} should be remembered until sign-up"
    assert_includes response.body, 'Rae Referrer'

    friend = sign_up("friend#{SecureRandom.hex(3)}")
    assert_equal @referrer, friend.received_referral&.referrer, "#{path} should credit the referrer"
  end

  test "a referral link counts on any page" do
    universe = Universe.create!(user: @referrer, name: 'Shared', privacy: 'public')

    ['/', '/users/sign_up', '/forum', universe_path(universe)].each do |path|
      assert_link_credits "#{path}?referral=#{@code}"
    end
  end

  test "invite emails credit the universe's owner, including ones already sent" do
    universe = Universe.create!(user: @referrer, name: 'Private', privacy: 'private')
    invite   = Contributor.create!(universe: universe, email: 'invitee@example.com')
    email    = CollaborationMailer.contributor_invitation(@referrer, invite.email, universe, invite.invite_token)

    parts = email.multipart? ? [email.html_part, email.text_part] : [email]
    parts.each do |part|
      link = part.body.decoded[%r{https?://[^\s"<]*/universe_invite\?[^\s"<]*}]
      assert link, 'the email should link to the invitation'
      assert_link_credits URI.parse(CGI.unescapeHTML(link)).request_uri
    end

    assert_link_credits "/?referral_code=#{@code}"
  end

  test "gift links credit the giver, including the old address" do
    PageUnlockPromoCode.create!(code: 'PP-GIFT', page_types: %w[Creature], uses_remaining: 1, days_active: 31)

    get "/redeem/PP-GIFT?referral=#{@code}"
    assert_redirected_to gift_code_path('PP-GIFT', referral: @code)
    assert_link_credits gift_code_path('PP-GIFT', referral: @code)
  end

  test "a later sign-up in the same browser isn't credited to an earlier link" do
    get "/?referral=#{@code}"
    sign_up('first')
    sign_out :user

    assert_nil sign_up('second').received_referral
  end

  test "a code that isn't a plain string, or isn't anyone's, is ignored" do
    get '/?referral[]=a'
    assert_response :success
    get '/?referral=nobody'
    get new_user_registration_path
    assert_response :success
    assert_nil sign_up('friend').received_referral
  end

  test "the page shows what's earned, who's unconfirmed, and deleted accounts" do
    confirmed, unconfirmed, deleted = %w[confirmed unconfirmed deleted].map do |name|
      User.create!(name: name, email: "#{name}@example.com", password: 'password').tap { |user| Referral.record(user, @code) }
    end
    confirmed.reload.confirm
    deleted.reload.confirm
    deleted.destroy

    sign_in @referrer
    get referrals_path
    assert_response :success
    assert_includes response.body, '200MB'
    assert_includes response.body, 'Deleted account'
    assert_equal 1, response.body.scan('confirmed their email yet').size

    # Each follow button follows the person on its own row
    [confirmed, unconfirmed].each do |person|
      assert_select "form[action='#{user_followings_path}'] input[name='user_following[followed_user_id]'][value='#{person.id}']", 1
    end
    post user_followings_path, params: { user_following: { followed_user_id: unconfirmed.id } }
    get referrals_path
    following = @referrer.user_followings.find_by!(followed_user_id: unconfirmed.id)
    assert_select "form[action='#{user_following_path(following)}'] button", 1
  end
end
