require 'test_helper'

# Creating Premium codes from the admin Promo Codes page.
class AdminPromoCodesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = users(:one)
    @admin.update_columns(site_administrator: true)
    sign_in @admin
  end

  def premium_types
    Rails.application.config.content_types[:premium].map(&:name)
  end

  def create_code(**overrides)
    post admin_create_promo_path, params: {
      page_unlock_promo_code: {
        code: 'SPRING-2027', uses_remaining: '50', days_active: '31', page_types: %w[Creature Flora]
      }.merge(overrides)
    }
  end

  def assert_refused(message, **overrides)
    assert_no_difference -> { PageUnlockPromoCode.count } do
      create_code(**overrides)
    end
    assert_response :unprocessable_entity
    assert_select '[role=alert] li', text: message
  end

  test "the page offers a form with every Premium page type checked" do
    get admin_promos_path

    assert_response :success
    assert_select "form[action='#{admin_create_promo_path}'] input[type=checkbox]" do |boxes|
      assert_equal premium_types, boxes.map { |box| box['value'] }
      assert boxes.all? { |box| box['checked'] }
    end
    css_select("form[action='#{admin_create_promo_path}'] label[for]").each do |label|
      assert_select "##{label['for']}", { count: 1 }, "the #{label.text} label isn't linked to a field"
    end
  end

  test "an admin can create a code and it can be redeemed" do
    assert_difference -> { PageUnlockPromoCode.count }, 1 do
      create_code(code: ' SPRING-2027 ', internal_description: 'Spring giveaway', description: 'Happy spring')
    end
    assert_redirected_to admin_promos_path
    assert_equal 'Created promo code SPRING-2027.', flash[:notice]

    code = PageUnlockPromoCode.find_by!(code: 'SPRING-2027')
    assert_equal %w[Creature Flora], code.page_types
    assert_equal 50, code.uses_remaining
    assert_equal 31, code.days_active
    assert_equal 'Spring giveaway', code.internal_description
    assert_equal 'Happy spring', code.description

    follow_redirect!
    assert_select 'td', text: 'SPRING-2027'

    sign_in users(:two)
    post redeem_path, params: { promotional_code: { promo_code: 'SPRING-2027' } }
    assert_equal 'Promo code successfully activated!', flash[:notice]
    assert_equal %w[Creature Flora], users(:two).promotions.pluck(:content_type).sort
    assert_equal 49, code.reload.uses_remaining
  end

  test "a blank code gets a random one" do
    2.times { create_code(code: '') }

    codes = PageUnlockPromoCode.order(id: :desc).limit(2).pluck(:code)
    codes.each { |code| assert_match(/\A[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}\z/, code) }
    assert_equal 2, codes.uniq.size
  end

  test "a code that already exists is refused" do
    assert_refused 'Code has already been taken', code: page_unlock_promo_codes(:one).code
  end

  test "a code that wouldn't work in a gift link is refused" do
    assert_refused 'Code can only use letters, numbers, dashes and underscores', code: 'SPRING 50%'
  end

  test "uses and days have to be sensible whole numbers" do
    assert_refused 'Uses remaining must be greater than 0', uses_remaining: '0'
    assert_refused 'Uses remaining must be less than or equal to 1000000', uses_remaining: '99999999999'
    assert_refused 'Uses remaining must be an integer', uses_remaining: '1.5'
    assert_refused 'Days active is not a number', days_active: ''
    assert_refused 'Days active must be less than or equal to 3650', days_active: '99999999999'
  end

  test "at least one Premium page type is needed" do
    assert_refused 'Page types need at least one page type selected', page_types: []
    assert_refused 'Page types need at least one page type selected', page_types: %w[User Nonsense]
  end

  test "a refused form keeps what was typed" do
    create_code(uses_remaining: '0', internal_description: 'Keep me')

    assert_select "input[name='page_unlock_promo_code[code]'][value='SPRING-2027']"
    assert_select "input[name='page_unlock_promo_code[internal_description]'][value='Keep me']"
    assert_select 'input[type=checkbox][checked]', count: 2
  end

  test "people who aren't admins can't create codes" do
    sign_in users(:two)
    assert_no_difference -> { PageUnlockPromoCode.count } do
      # The admin routes don't exist for them.
      assert_raises(ActionController::RoutingError) { create_code }
    end

    sign_out :user
    assert_no_difference -> { PageUnlockPromoCode.count } do
      create_code
    end
    assert_redirected_to new_user_session_path
  end
end
