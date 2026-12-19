require 'test_helper'

class ProfileWebsiteLinkTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
  end

  test "a web address on the profile is shown as a link" do
    @user.update_column(:website, 'https://example.com/me')
    get user_path(@user)

    assert_response :success
    assert_select 'a[href=?]', 'https://example.com/me', text: 'https://example.com/me'
  end

  test "older saved values that aren't web addresses are shown as text, not links" do
    ['javascript:alert(1)', ' JavaScript:alert(1)', "java\tscript:alert(1)", 'data:text/html,hi'].each do |value|
      @user.update_column(:website, value)
      get user_path(@user)

      assert_response :success
      assert_select 'a[href*=?]', 'script:', count: 0
      assert_select 'a[href^=?]', 'data:', count: 0
      assert_includes response.body, ERB::Util.html_escape(value.strip)
    end
  end
end
