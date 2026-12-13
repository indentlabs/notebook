require 'test_helper'

class ExternalUrlTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "normalize adds https to bare hosts and leaves full addresses alone" do
    assert_equal 'https://example.com',          ExternalUrl.normalize('example.com')
    assert_equal 'https://www.example.com/a?b=c', ExternalUrl.normalize('  www.example.com/a?b=c ')
    assert_equal 'https://example.com:8080/x',   ExternalUrl.normalize('example.com:8080/x')
    assert_equal 'https://localhost:3000',       ExternalUrl.normalize('localhost:3000')
    assert_equal 'http://example.com',           ExternalUrl.normalize('http://example.com')
    assert_equal 'HTTPS://example.com',          ExternalUrl.normalize('HTTPS://example.com')
    assert_equal '',                             ExternalUrl.normalize('   ')
    assert_nil ExternalUrl.normalize(nil)
  end

  test "normalize does not turn other schemes into web addresses" do
    %w(javascript:alert(1) JavaScript:alert(1) data:text/html,hi vbscript:x mailto:a@b.c /relative).each do |value|
      assert_equal value, ExternalUrl.normalize(value)
      assert_not ExternalUrl.valid?(ExternalUrl.normalize(value)), value
    end
  end

  test "href_for accepts http and https addresses" do
    assert_equal 'https://example.com',          ExternalUrl.href_for('https://example.com')
    assert_equal 'http://example.com/path?q=1',  ExternalUrl.href_for(' http://example.com/path?q=1 ')
    assert_equal 'HTTPS://Example.com',          ExternalUrl.href_for('HTTPS://Example.com')
  end

  test "href_for rejects everything else" do
    [
      nil, '', '   ',
      'javascript:alert(1)', 'JAVASCRIPT:alert(1)', ' javascript:alert(1)',
      "java\tscript:alert(1)", "java\nscript:alert(1)", "\u0001javascript:alert(1)",
      'data:text/html;base64,PHNjcmlwdD4=', 'vbscript:msgbox(1)',
      'ftp://example.com', 'mailto:someone@example.com',
      'example.com', '//example.com', '/users/1',
      'https://', 'http:///path', 'https:example.com',
      "https://example.com/\njavascript:alert(1)", 'https://exa mple.com',
      'http://[not a host'
    ].each do |value|
      assert_nil ExternalUrl.href_for(value), "expected #{value.inspect} to be rejected"
    end
  end
end
