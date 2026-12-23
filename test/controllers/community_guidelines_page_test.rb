require 'test_helper'

class CommunityGuidelinesPageTest < ActionDispatch::IntegrationTest
  test 'the contact link shows the email address' do
    get help_community_guidelines_path

    assert_response :success
    assert_select "a.underline[href='mailto:#{ForumGuidelines::CONTACT_EMAIL}']", text: ForumGuidelines::CONTACT_EMAIL
  end
end
