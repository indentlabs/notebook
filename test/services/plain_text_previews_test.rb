require 'test_helper'

# Rails 8 made strip_tags also encode quotes and apostrophes. Previews that
# squish the stripped text lose its "already escaped" mark and get escaped
# again, so they would show it&#39;s on the page; the community API would
# start sending it&#39;s too. These keep both as they were.
class PlainTextPreviewsTest < ActionView::TestCase
  BODY = %q(<p>Fish &amp; chips,  "quoted" and it's   <b>bold</b></p>)

  test "the community API excerpt keeps quotes and apostrophes as plain text" do
    presenter = CommunityApiPresenter.new(viewer: nil, base_url: 'https://example.com')

    assert_equal %q(Fish &amp; chips, "quoted" and it's bold), presenter.excerpt(BODY)
  end

  test "squished previews are escaped exactly once" do
    preview = truncate(CGI.unescapeHTML(strip_tags(BODY).to_s).squish, length: 120)

    assert_equal %q(Fish &amp; chips, &quot;quoted&quot; and it&#39;s bold), preview
    assert_not_includes preview, '&amp;#39;'
  end
end
