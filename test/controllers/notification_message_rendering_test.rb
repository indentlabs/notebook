require 'test_helper'

class NotificationMessageRenderingTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  MARKUP_NAME = %q(<img src=x onerror="window.__unsafe=1">Sam)

  setup do
    @follower = users(:one)
    @followed = users(:two)
  end

  test "following someone escapes the follower's name in the notification" do
    @follower.update_columns(name: MARKUP_NAME, username: nil)
    sign_in @follower

    post user_followings_path, params: { user_following: { followed_user_id: @followed.id } }

    notification = @followed.notifications.order(:id).last
    assert_equal 'followed-by-user', notification.reference_code
    assert_includes notification.message_html, '&lt;img src=x onerror=&quot;window.__unsafe=1&quot;&gt;Sam'
    assert_not_includes notification.message_html, '<img'
  end

  test "notification pages clean messages saved before" do
    @followed.notifications.create!(
      message_html: %(<div><span class='purple-text text-darken-2 fixed inset-0'>#{MARKUP_NAME}</span> is now following you.<script>window.__unsafe=1</script><a href="javascript:window.__unsafe=1">x</a></div>),
      icon: 'person', icon_color: 'purple', happened_at: Time.current, passthrough_link: '/'
    )
    sign_in @followed

    get notifications_path
    assert_response :success
    assert_includes response.body, 'is now following you.'
    assert_includes response.body, "<span class=\"purple-text text-darken-2\">Sam</span>"
    assert_not_includes response.body, 'window.__unsafe'
  end

  test "keeps the markup the app's own notifications use" do
    html = %(<div class="yellow-text text-darken-4">You signed up!</div>) +
           %(🎉 <strong>Sam</strong> shared your <span class="blue bg-cyan-700 text-white px-1 rounded">Character</span>)
    assert_equal html, Notification.new(message_html: html).display_message_html
  end

  test "blank messages render as nothing" do
    assert_equal '', Notification.new(message_html: nil).display_message_html
  end
end
