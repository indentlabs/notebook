require 'test_helper'

# Forms now carry URL-safe CSRF tokens (- and _ instead of + and /). Pages and
# sessions from before that switch hold tokens in the old format, and those
# must keep working so nobody's form fails right after a deploy.
class CsrfTokenFormatTest < ActionDispatch::IntegrationTest
  PASSWORD = 'correct horse'

  setup do
    @document = Document.create!(user: users(:one), title: 'Locked', body: '<p>UNLOCKEDBODY</p>', privacy: 'private')
    @document.protect_with_password(PASSWORD)
    Rack::Attack.reset!
  end

  teardown do
    Rack::Attack.reset!
  end

  test "forms get URL-safe tokens" do
    with_forgery_protection do
      # Enough samples that a + or / would show up if tokens weren't URL-safe
      tokens = 20.times.map do
        get document_path(@document)
        form_token
      end

      tokens.each { |token| assert_match(/\A[A-Za-z0-9_-]+=*\z/, token) }
    end
  end

  test "a token in the old format from a page rendered before the switch is accepted" do
    with_forgery_protection do
      old_token = nil
      # Retry until the old encoding actually differs, so the test can't pass
      # by accident on a token with no - or _ in it
      20.times do
        get document_path(@document)
        old_token = form_token.tr('-_', '+/')
        break if old_token.match?(%r{[+/]})
      end
      assert_match %r{[+/]}, old_token

      post unlock_document_path(@document), params: { password: PASSWORD, authenticity_token: old_token }
      follow_redirect!

      assert_includes response.body, 'UNLOCKEDBODY'
    end
  end

  test "a session token stored in the old format still decodes" do
    raw = SecureRandom.random_bytes(ActionController::RequestForgeryProtection::AUTHENTICITY_TOKEN_LENGTH)
    raw = SecureRandom.random_bytes(raw.bytesize) until Base64.strict_encode64(raw).match?(%r{[+/]})

    decoded = ApplicationController.new.send(:decode_csrf_token, Base64.strict_encode64(raw))

    assert_equal raw, decoded
  end

  private

  def form_token
    css_select('form[action$="/unlock"] input[name=authenticity_token]').first['value']
  end

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end
end
