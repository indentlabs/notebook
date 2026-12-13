require 'test_helper'

class AdminHateWatchTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "flagged messages are shown as text with their trigger words highlighted" do
    sender = users(:one)
    recipient = users(:two)
    recipient.update_columns(username: 'moderation-recipient')
    form = Thredded::PrivateTopicForm.new(
      title: 'Hello',
      content: 'well shit <img src=x data-probe="1"><b>bold</b>',
      user: sender,
      user_ids: [recipient.id]
    )
    form.save || flunk("Couldn't create the message")

    admin = users(:two)
    admin.update_columns(site_administrator: true)
    sign_in admin

    get '/admin/hatewatch/profanity'
    assert_response :success

    content = Nokogiri::HTML(response.body).css('div.overflow-y-auto').find { |div| div.text.include?('well') }
    assert content, 'flagged message not shown'
    assert_empty content.css('img, b')
    assert_equal 'shit', content.at_css('mark').text
    assert_includes content.text, '<img src=x data-probe="1"><b>bold</b>'
  end
end
