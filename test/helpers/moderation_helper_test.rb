require 'test_helper'

class ModerationHelperTest < ActionView::TestCase
  include ModerationHelper

  test 'wraps trigger words in mark tags' do
    html = highlight_moderation_triggers('you are a jerk, jerk', ['jerk'])
    assert html.html_safe?
    assert_equal 2, Nokogiri::HTML.fragment(html).css('mark').size
    assert_includes html, '<mark class="bg-red-200'
  end

  test 'escapes markup in the content' do
    html = highlight_moderation_triggers('jerk <b onclick="x()">hi</b> & bye', ['jerk'])
    fragment = Nokogiri::HTML.fragment(html)
    assert_empty fragment.css('b')
    assert_equal ['mark'], fragment.children.select(&:element?).map(&:name)
    assert_includes html, '&lt;b onclick=&quot;x()&quot;&gt;hi&lt;/b&gt; &amp; bye'
  end

  test 'escapes markup inside a trigger' do
    html = highlight_moderation_triggers('a <i>b</i>', ['<i>b</i>'])
    fragment = Nokogiri::HTML.fragment(html)
    assert_empty fragment.css('i')
    assert_equal '<i>b</i>', fragment.at_css('mark').text
  end

  test 'returns escaped content when there are no triggers' do
    assert_equal '&lt;p&gt;', ERB::Util.html_escape(highlight_moderation_triggers('<p>', []))
  end
end
