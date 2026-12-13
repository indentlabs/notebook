require 'test_helper'

class UserWebsiteTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "a bare host is saved as an https address" do
    @user.update!(website: '  example.com/me ')
    assert_equal 'https://example.com/me', @user.reload.website
  end

  test "http and https addresses are saved as typed" do
    @user.update!(website: 'http://example.com')
    assert_equal 'http://example.com', @user.reload.website
  end

  test "a blank website is allowed" do
    @user.update!(website: '')
    assert @user.valid?
  end

  test "addresses that aren't http or https are refused" do
    ['javascript:alert(1)', 'JavaScript:void(0)', " javascript:alert(1)", "java\tscript:alert(1)",
     'data:text/html,hi', 'vbscript:x', 'ftp://example.com', 'mailto:a@example.com'].each do |value|
      @user.website = value
      assert_not @user.valid?, "expected #{value.inspect} to be refused"
      assert @user.errors[:website].any?
    end
  end

  test "an older saved value doesn't block saving other settings" do
    @user.update_column(:website, 'javascript:alert(1)')
    @user.reload
    @user.name = 'New name'
    assert @user.save, @user.errors.full_messages.to_sentence
  end
end
