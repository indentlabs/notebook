require 'test_helper'

# Pins what our HTML-handling gems (nokogiri, loofah, rails-html-sanitizer,
# sanitize, html-pipeline, redcarpet) do to user-written content.
#
# Routine updates to these gems ship security fixes that also change their
# output: a tag that used to survive gets stripped, entities get encoded
# differently, whitespace moves. None of that raises an error, so the route
# smoke test can't see it, but users would see their writing render
# differently. This test runs a fixed corpus through every path user content
# takes and compares the result with test/fixtures/files/html_output_snapshot.yml.
#
# When it fails after a gem update, read the diff. If the new output is fine
# (or safer), accept it with:
#
#   UPDATE_HTML_SNAPSHOT=1 bin/rails test test/lint/html_output_snapshot_test.rb
#
# and commit the updated snapshot alongside the Gemfile.lock change, so the
# reviewer sees exactly what changed for users.
class HtmlOutputSnapshotTest < ActiveSupport::TestCase
  SNAPSHOT_PATH = Rails.root.join('test/fixtures/files/html_output_snapshot.yml')

  # Kept free of bare URLs: the forum pipeline would try to onebox them.
  CORPUS = {
    'plain_text'          => "Just a sentence about a dragon named Ember.",
    'paragraphs'          => "First paragraph.\n\nSecond paragraph\nwith a soft break.",
    'markdown'            => "# Heading\n\n**bold**, *italic*, `code`, ~~strike~~\n\n- one\n- two\n\n> a quote",
    'basic_html'          => '<p>Hello <b>bold</b> <i>italic</i> <u>under</u> <em>em</em> <strong>strong</strong></p>',
    'lists_and_headings'  => '<h1>Title</h1><h2>Sub</h2><ol><li>one</li><li>two</li></ol><ul><li>a</li></ul>',
    'table'               => '<table><thead><tr><th>Name</th></tr></thead><tbody><tr><td>Ember</td></tr></tbody></table>',
    'link'                => '<a href="/plan/characters/1" title="Ember" target="_blank" rel="noopener">Ember</a>',
    'image'               => '<img src="/images/x.png" alt="map" width="100" height="50">',
    'inline_styles'       => '<p style="color: red; text-align: center; position: fixed">styled</p><span class="x" style="font-weight:bold">span</span>',
    'script_tag'          => 'before<script>alert(1)</script>after',
    'style_tag'           => '<style>body { display: none }</style>visible',
    'event_handlers'      => '<img src="x" onerror="alert(1)"><div onclick="alert(2)">click</div>',
    'javascript_href'     => '<a href="javascript:alert(1)">bad</a> <a href="JaVaScRiPt:alert(1)">bad2</a>',
    'data_uri'            => '<a href="data:text/html;base64,PHNjcmlwdD4=">data</a><img src="data:image/png;base64,iVBORw0KGgo=">',
    'iframe_and_object'   => '<iframe src="/embed"></iframe><object data="x.swf"></object><embed src="x.swf">',
    'svg_and_math'        => '<svg><script>alert(1)</script><a xlink:href="javascript:alert(1)">x</a></svg><math><mi>x</mi></math>',
    'form_elements'       => '<form action="/x"><input name="a" value="b"><button>go</button><textarea>t</textarea></form>',
    'comments_and_cdata'  => 'a<!-- hidden -->b<![CDATA[ c ]]>d',
    'entities'            => 'Fish &amp; chips &lt;3 &quot;quoted&quot; &#39;single&#39; &copy; &nbsp; caf&eacute; — “smart” ‘quotes’',
    'raw_ampersands'      => 'Tom & Jerry < Spike > Tyke "and" \'friends\'',
    'unicode'             => 'Émile 東京 🐉 Ελληνικά עברית',
    'malformed'           => '<p>unclosed <b>bold <i>both</p> stray </div> <a href="x">open',
    'nested_quotes'       => '<blockquote><blockquote>deep</blockquote></blockquote>',
    'code_block'          => "```\n<b>not bold</b>\n```\n\n<pre><code>x &lt; y</code></pre>",
    'content_link_token'  => 'Meet [[Character-1]] in [[Location-2]].',
    'whitespace'          => "  leading\t\ttabs  \n\n\n  trailing  ",
    'empty'               => '',
  }.freeze

  test 'HTML-handling gems still produce the snapshotted output for user content' do
    actual = render_corpus

    if ENV['UPDATE_HTML_SNAPSHOT'].present?
      File.write(SNAPSHOT_PATH, actual.to_yaml(line_width: -1))
      skip "Wrote #{SNAPSHOT_PATH.relative_path_from(Rails.root)}; review and commit it."
    end

    assert File.exist?(SNAPSHOT_PATH),
           "No snapshot yet. Run UPDATE_HTML_SNAPSHOT=1 bin/rails test #{__FILE__.sub("#{Rails.root}/", '')}"

    expected = YAML.safe_load(File.read(SNAPSHOT_PATH))
    changes = []
    (expected.keys | actual.keys).sort.each do |key|
      next if expected[key] == actual[key]

      changes << "#{key}\n      was: #{expected[key].inspect}\n      now: #{actual[key].inspect}"
    end

    assert changes.empty?,
           "#{changes.size} output(s) changed. If the new output is intended, re-run with UPDATE_HTML_SNAPSHOT=1 " \
           "and commit the snapshot:\n\n  #{changes.join("\n\n  ")}\n"
  end

  private

  def render_corpus
    helpers = ActionController::Base.helpers
    forum   = Thredded::ContentFormatter.new(ApplicationController.new.view_context)

    CORPUS.each_with_object({}) do |(name, input), out|
      {
        'sanitize'          => -> { helpers.sanitize(input).to_s },
        'strip_tags'        => -> { helpers.strip_tags(input).to_s },
        'content_formatter' => -> { ContentFormatterService.show(text: input.dup, viewing_user: User.new).to_s },
        'sanitize_content_formatter' => -> { helpers.sanitize(ContentFormatterService.show(text: input.dup, viewing_user: User.new)).to_s },
        'forum_post'        => -> { forum.format_content(input).to_s },
        'nokogiri_text'     => -> { Nokogiri::HTML(input).text },
        'nokogiri_roundtrip' => -> { Nokogiri::HTML::DocumentFragment.parse(input).to_html },
      }.each do |path, render|
        out["#{name}.#{path}"] = begin
          render.call
        rescue StandardError => e
          "raised #{e.class}"
        end
      end
    end
  end
end
