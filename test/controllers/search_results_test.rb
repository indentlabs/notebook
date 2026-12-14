require 'test_helper'

# Search matches page names across every page type in one query, and only loads
# the pages on the results page it shows.
class SearchResultsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user  = users(:one)
    @other = users(:two)
    %w[Character Location].each do |type|
      UserContentTypeActivator.find_or_create_by!(user: @user, content_type: type)
    end
    UserContentTypeActivator.where(user: @user, content_type: 'Item').delete_all
    sign_in @user
  end

  def statements_during
    statements = []
    counter = ->(*, payload) { statements << payload[:sql] unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { yield }
    statements
  end

  test 'finds pages and documents by name with the same visibility rules as before' do
    Character.create!(user: @user, name: 'Zephyrine Vale', privacy: 'private')
    Location.create!(user: @user, name: 'Zephyrine Harbor', privacy: 'private')
    Document.create!(user: @user, title: 'Zephyrine notes')
    Character.create!(user: @user, name: 'Zephyrine Archived', privacy: 'private', archived_at: Time.current)
    Character.create!(user: @user, name: 'Zephyrine Deleted', privacy: 'private').destroy
    Item.create!(user: @user, name: 'Zephyrine Item', privacy: 'private') # Items are turned off for this user
    Character.create!(user: @other, name: 'Zephyrine Stranger', privacy: 'public')

    get '/search', params: { q: 'zephyrine' }
    assert_response :success

    assert_includes response.body, 'Zephyrine Vale'
    assert_includes response.body, 'Zephyrine Harbor'
    assert_includes response.body, 'Zephyrine notes'
    refute_includes response.body, 'Zephyrine Archived'
    refute_includes response.body, 'Zephyrine Deleted'
    refute_includes response.body, 'Zephyrine Item'
    refute_includes response.body, 'Zephyrine Stranger'
  end

  test 'every word of a multi-word search must be in the name' do
    Character.create!(user: @user, name: 'Quillon Bright', privacy: 'private')
    Character.create!(user: @user, name: 'Quillon Dark', privacy: 'private')

    get '/search', params: { q: 'quillon bright' }
    assert_response :success
    assert_includes response.body, 'Quillon Bright'
    refute_includes response.body, 'Quillon Dark'
  end

  test 'name matching is one query however many page types there are' do
    Character.create!(user: @user, name: 'Marrowind', privacy: 'private')
    get '/search', params: { q: 'marrowind' } # warm up

    statements = statements_during { get '/search', params: { q: 'marrowind' } }
    name_searches = statements.grep(/LOWER\(name\) LIKE/i)

    assert_equal 1, name_searches.size, name_searches.join("\n")
    assert_includes response.body, 'Marrowind'
  end

  test 'results load only the pages shown, not every page the user owns' do
    Character.create!(user: @user, name: 'Thistlewaite', privacy: 'private')
    now = Time.current
    Location.insert_all(40.times.map { |i| { user_id: @user.id, name: "Filler #{i}", page_type: 'Location', privacy: 'private', created_at: now, updated_at: now } })

    full_loads = 0
    counter = Module.new { define_method(:content) { |**args| full_loads += 1; super(**args) } }
    User.prepend(counter)
    get '/search', params: { q: 'thistlewaite' }

    assert_includes response.body, 'Thistlewaite'
    assert_equal 0, full_loads, 'search results should not load every page the user owns'
  ensure
    counter&.send(:remove_method, :content)
  end
end
