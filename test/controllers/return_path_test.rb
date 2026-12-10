require 'test_helper'

class ReturnPathTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  OFFSITE_TARGETS = [
    'https://elsewhere.example.org/page',
    '//elsewhere.example.org/page',
    '/\\elsewhere.example.org/page',
    '\\\\elsewhere.example.org',
    "/\t/elsewhere.example.org",
    'http://www.example.com.elsewhere.example.org/',
    'http://www.example.com@elsewhere.example.org/',
    'javascript:alert(1)',
    'ftp://www.example.com/file'
  ].freeze

  setup do
    @user = users(:one)
    sign_in @user
  end

  test "return_to follows a local path" do
    get dashboard_path(universe: 'all', return_to: '/plan/characters?sort=name')
    assert_redirected_to '/plan/characters?sort=name'
  end

  test "return_to follows a full URL on this site, reduced to its path" do
    get dashboard_path(universe: 'all', return_to: 'http://www.example.com/plan/locations#top')
    assert_equal '/plan/locations#top', URI(response.location).request_uri + '#' + URI(response.location).fragment.to_s
    assert_equal 'www.example.com', URI(response.location).host
  end

  test "return_to ignores anything that isn't on this site" do
    OFFSITE_TARGETS.each do |target|
      get dashboard_path(universe: 'all', return_to: target)
      assert_not_equal 302, response.status, "followed #{target.inspect}"
    end
  end

  test "redirect overrides on page creation only follow local paths" do
    post characters_path, params: { character: { name: 'Local' }, redirect_override: '/plan/characters' }
    assert_redirected_to '/plan/characters'

    OFFSITE_TARGETS.each_with_index do |target, i|
      post characters_path, params: { character: { name: "Offsite #{i}" }, redirect_override: target }
      assert_equal 'www.example.com', URI(response.location).host, "followed #{target.inspect}"
      assert_match %r{\A/plan/characters/\d+}, URI(response.location).path
    end
  end

  test "override redirect paths only follow local paths" do
    character = Character.create!(name: 'Someone', user: @user)

    patch character_path(character), params: { character: { name: 'Renamed' }, override: { redirect_path: '/prompts' } }
    assert_redirected_to '/prompts'

    OFFSITE_TARGETS.each do |target|
      patch character_path(character), params: { character: { name: 'Renamed' }, override: { redirect_path: target } }
      assert_equal 'www.example.com', URI(response.location).host, "followed #{target.inspect}"
    end

    patch character_path(character), params: { character: { name: 'Renamed' }, override: 'not-a-hash' }
    assert_equal 'www.example.com', URI(response.location).host
  end

  test "saving settings returns to the settings page it came from, only on this site" do
    put user_registration_path, params: { user: { bio: 'Hi' } }, headers: { 'HTTP_REFERER' => 'http://www.example.com/users/edit?tab=profile' }
    assert_redirected_to '/users/edit?tab=profile'

    OFFSITE_TARGETS.each do |target|
      put user_registration_path, params: { user: { bio: 'Hi' } }, headers: { 'HTTP_REFERER' => target }
      assert_equal 'www.example.com', URI(response.location).host, "followed #{target.inspect}"
    end
  end

  test "starting a forum topic follows a local next page but never an offsite one" do
    @user.update_columns(created_at: 2.days.ago)
    messageboard = Thredded::Messageboard.create!(name: 'General')

    post thredded.messageboard_topics_path(messageboard), params: { topic: { title: 'Local', content: 'Hi' }, next_page: '/forum' }
    assert_redirected_to '/forum'

    OFFSITE_TARGETS.each_with_index do |target, i|
      begin
        post thredded.messageboard_topics_path(messageboard), params: { topic: { title: "Offsite #{i}", content: 'Hi' }, next_page: target }
      rescue RuntimeError => e
        # Thredded refuses next_page values it doesn't recognise outright.
        assert_match 'Unexpected value for next page', e.message
        next
      end
      assert_equal 'www.example.com', URI(response.location).host, "followed #{target.inspect}"
    end
  end
end
