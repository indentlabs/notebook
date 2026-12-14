require 'test_helper'

class DocumentHtmlSanitizerTest < ActiveSupport::TestCase
  def clean(html)
    DocumentHtmlSanitizer.sanitize(html)
  end

  test "keeps the formatting the document editor produces" do
    html = <<~HTML.strip
      <h2>Chapter One</h2><h3>Part</h3><h4>Scene</h4>
      <p>Some <b>bold</b>, <strong>strong</strong>, <i>italic</i>, <em>em</em>, <u>underlined</u> and <strike>struck</strike> <s>text</s>.</p>
      <p style="text-align:center;">Centered</p><div style="text-align:right;">Right<br>
      </div>
      <ol><li>One</li></ol><ul><li>Two</li></ul>
      <blockquote>Quoted</blockquote>
      <p><a href="https://example.com/page" target="_blank" rel="noopener">a link</a></p>
    HTML

    assert_equal html, clean(html)
  end

  test "keeps common pasted formatting" do
    html = '<table><tbody><tr><td colspan="2"><span style="color:rgb(255, 0, 0);">Red</span></td></tr></tbody></table><img src="https://example.com/a.png" alt="A map">'
    assert_equal html, clean(html)
  end

  test "keeps page links and their colours" do
    html = '<span class="inline-link"><span class="text-lighten-1 brown-text text-yellow-700"><a class="content_link character-link" href="/plan/characters/1">Bob</a></span></span>'
    assert_equal html, clean(html)
  end

  test "keeps [[page-id]] tokens as text" do
    assert_equal '<p>Meet [[character-12]].</p>', clean('<p>Meet [[character-12]].</p>')
  end

  test "removes scripts, styles, frames and forms" do
    result = clean(<<~HTML)
      <p>Before</p>
      <script>alert(1)</script>
      <style>body { display: none }</style>
      <iframe src="https://example.com"></iframe>
      <form action="https://example.com"><input name="password"><button>Go</button></form>
      <svg><script>alert(1)</script></svg>
      <math><mtext><table><mglyph><style><img src=x onerror=alert(1)></style></mglyph></table></mtext></math>
      <p>After</p>
    HTML

    %w(<script <style <iframe <form <input <button <svg <math <img alert display).each do |fragment|
      assert_not_includes result, fragment
    end
    assert_includes result, '<p>Before</p>'
    assert_includes result, '<p>After</p>'
  end

  test "removes event handler attributes" do
    result = clean('<p onclick="alert(1)">Hi</p><img src="https://example.com/a.png" onerror="alert(1)"><b onmouseover="alert(1)">x</b>')
    assert_equal '<p>Hi</p><img src="https://example.com/a.png"><b>x</b>', result
  end

  test "removes unsafe link and image protocols" do
    result = clean(<<~HTML)
      <a href="javascript:alert(1)">a</a>
      <a href="JaVaScRiPt:alert(1)">b</a>
      <a href="java&#x09;script:alert(1)">c</a>
      <a href="vbscript:msgbox(1)">d</a>
      <a href="data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==">e</a>
      <img src="javascript:alert(1)">
    HTML

    assert_not_includes result.downcase, 'javascript'
    assert_not_includes result.downcase, 'vbscript'
    assert_not_includes result, 'data:text/html'
  end

  test "removes unsafe inline styles" do
    result = clean('<p style="background-image: url(javascript:alert(1)); color: red;">x</p><p style="position: fixed; top: 0;">y</p>')
    assert_not_includes result, 'url('
    assert_not_includes result, 'position'
    assert_includes result, 'color:red;'
  end

  test "drops classes the app doesn't put in bodies" do
    assert_equal '<p>x</p>', clean('<p class="fixed inset-0 z-50">x</p>')
    assert_equal '<a class="content_link" href="/a">x</a>', clean('<a class="content_link hidden" href="/a">x</a>')
  end

  test "keeps only the targets and attributes it knows" do
    assert_equal '<a href="https://example.com">x</a>', clean('<a href="https://example.com" target="_top" data-x="1" onfocus="x()">x</a>')
    assert_equal '<a href="https://example.com" target="_blank" rel="noopener">x</a>', clean('<a href="https://example.com" target="_blank">x</a>')
  end

  test "removes comments and escapes stray markup characters" do
    assert_equal '<p>a &lt; b</p>', clean('<p>a < b<!-- note --></p>')
  end

  test "cleaning twice changes nothing more" do
    html = '<h2>Title</h2><p style="text-align: center;">One<br></p><div>Two<br></div><ul><li><a href="https://example.com" target="_blank">x</a></li></ul>'
    once = clean(html)
    assert_equal once, clean(once)
  end

  test "breaks up page-link tokens inside attributes" do
    assert_equal '<a href="/x" title="[ [character-1]]">x</a>', clean('<a href="/x" title="[[character-1]]">x</a>')
  end

  test "keeps list numbering" do
    html = '<ol start="5" type="a" reversed><li value="7">x</li></ol><ul type="square"><li>y</li></ul>'
    assert_equal '<ol start="5" type="a" reversed><li value="7">x</li></ol><ul type="square"><li>y</li></ul>', clean(html)
    assert_equal '<ol><li>x</li></ol>', clean('<ol start="x" type="button"><li value="one">x</li></ol>')
  end

  test "keeps older and less common formatting tags" do
    html = '<center>c</center><big>b</big><tt>t</tt><kbd>k</kbd><figure><img src="https://example.com/a.png"><figcaption>cap</figcaption></figure><details><summary>Spoiler</summary>hidden</details>'
    assert_equal html, clean(html)
  end

  test "keeps old-style table attributes" do
    html = '<table border="1" cellpadding="4" cellspacing="0"><tbody><tr><td bgcolor="#eeeeee" valign="top">x</td></tr></tbody></table>'
    assert_equal html, clean(html)
    assert_equal '<table><tbody><tr><td>x</td></tr></tbody></table>', clean('<table border="1px; x"><tbody><tr><td bgcolor="red; x" valign="javascript">x</td></tr></tbody></table>')
  end

  test "prefixes ids and anchors so jump links keep working" do
    assert_equal '<h2 id="user-content-ch1">One</h2><a href="#user-content-ch1">jump</a><a name="user-content-top"></a>',
                 clean('<h2 id="ch1">One</h2><a href="#ch1">jump</a><a name="top"></a>')
    assert_equal '<h2 id="user-content-ch1">One</h2>', clean('<h2 id="user-content-ch1">One</h2>')
    assert_equal '<p>x</p>', clean('<p id="a b" name="n">x</p>')
  end

  test "keeps YouTube and Vimeo embeds, sandboxed" do
    youtube = clean('<iframe width="560" height="315" src="https://www.youtube.com/embed/abc123?si=x" title="Video" frameborder="0" allow="autoplay; clipboard-write" allowfullscreen onload="x()">fallback</iframe>')
    assert_equal '<iframe width="560" height="315" src="https://www.youtube.com/embed/abc123?si=x" title="Video" frameborder="0" allow="fullscreen; picture-in-picture" allowfullscreen sandbox="allow-scripts allow-same-origin allow-presentation allow-popups" loading="lazy"></iframe>', youtube
    assert_equal youtube, clean(youtube)

    assert_includes clean('<iframe src="https://player.vimeo.com/video/12345?h=ab&amp;badge=0"></iframe>'), 'src="https://player.vimeo.com/video/12345?h=ab&amp;badge=0"'
    assert_includes clean('<iframe src="https://www.youtube-nocookie.com/embed/abc"></iframe>'), '<iframe'
  end

  test "drops every other iframe" do
    [
      '<iframe src="https://example.com/embed/x">text</iframe>',
      '<iframe src="https://www.youtube.com.example.com/embed/x"></iframe>',
      '<iframe src="https://www.youtube.com/watch?v=x"></iframe>',
      '<iframe src="javascript:alert(1)"></iframe>',
      '<iframe srcdoc="<b>x</b>"></iframe>',
    ].each { |html| assert_equal '', clean(html), html }

    assert_not_includes clean('<iframe src="https://www.youtube.com/embed/x" srcdoc="<b>x</b>"></iframe>'), 'srcdoc'
    assert_equal '<p>p</p>', clean('<p allowfullscreen allow="camera">p</p>')
  end

  test "handles blank bodies" do
    assert_equal '', clean(nil)
    assert_equal '', clean('')
  end
end
