require 'test_helper'

# Signed-out visitors are checked as nil (page.readable_by?(current_user)),
# never as a stand-in User.new. An unsaved User has no id, so anything that
# looks rows up by its id matches every row whose user_id is empty, such as
# contributor invites nobody has accepted yet.
class SignedOutViewerTest < ActiveSupport::TestCase
  PATTERNS = {
    /\|\|\s*User\.new\b/                         => 'pass current_user (nil when signed out) instead of `current_user || User.new`',
    /\?\s*current_user\s*:\s*User\.new\b/        => 'pass current_user (nil when signed out) instead of a blank User',
    /User\.new\.can_(read|update|delete)\?/      => 'use page.readable_by?(nil) to ask whether anyone can see a page',
    /viewing_user:\s*User\.new\b/                => 'default viewing_user to nil',
  }.freeze

  test "no code stands in a blank User for a signed-out visitor" do
    offenders = []
    Dir[Rails.root.join('app/**/*.{rb,erb}')].each do |path|
      File.foreach(path).with_index(1) do |line, number|
        PATTERNS.each do |pattern, hint|
          offenders << "#{path.sub("#{Rails.root}/", '')}:#{number}: #{hint}" if line.match?(pattern)
        end
      end
    end

    assert_empty offenders, "Signed-out visitors should be nil:\n  #{offenders.join("\n  ")}"
  end

  test "every authorizer treats an unsaved user as signed out" do
    Rails.application.eager_load!
    missing = ApplicationAuthorizer.descendants.reject do |authorizer|
      authorizer.ancestors.include?(ApplicationAuthorizer::TreatUnsavedUsersAsSignedOut)
    end

    assert_empty missing
  end
end
