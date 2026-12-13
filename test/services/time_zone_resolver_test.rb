require 'test_helper'

class TimeZoneResolverTest < ActiveSupport::TestCase
  test "zones with a name in the settings list resolve to it" do
    assert_equal 'Pacific Time (US & Canada)', TimeZoneResolver.rails_name_for('America/Los_Angeles')
    assert_equal 'Tokyo', TimeZoneResolver.rails_name_for('Asia/Tokyo')
    assert_equal 'Arizona', TimeZoneResolver.rails_name_for('America/Phoenix')
  end

  test "a city that shares a zone resolves to the zone named after it" do
    assert_equal 'London', TimeZoneResolver.rails_name_for('Europe/London')
    assert_equal 'Kolkata', TimeZoneResolver.rails_name_for('Asia/Kolkata')
  end

  test "zones without a name in the list resolve to one whose days end at the same moment" do
    assert_equal 'Eastern Time (US & Canada)', TimeZoneResolver.rails_name_for('America/Toronto')
    assert_equal 'Atlantic Time (Canada)', TimeZoneResolver.rails_name_for('America/Halifax')

    manila = TimeZoneResolver.rails_name_for('Asia/Manila')
    assert_equal 8.hours.to_i, ActiveSupport::TimeZone[manila].utc_offset
  end

  test "old names that browsers still report resolve" do
    assert_equal 'Kolkata', TimeZoneResolver.rails_name_for('Asia/Calcutta')
    assert TimeZoneResolver.rails_name_for('Europe/Kiev')
  end

  test "every spelling of UTC is UTC" do
    %w[UTC Etc/UTC GMT Etc/GMT].each { |name| assert_equal 'UTC', TimeZoneResolver.rails_name_for(name) }
  end

  test "anything else is nil" do
    assert_nil TimeZoneResolver.rails_name_for('Mars/Olympus_Mons')
    assert_nil TimeZoneResolver.rails_name_for('')
    assert_nil TimeZoneResolver.rails_name_for(nil)
  end

  test "iana_for gives a settings zone's IANA identifier" do
    assert_equal 'America/Los_Angeles', TimeZoneResolver.iana_for('Pacific Time (US & Canada)')
    assert_nil TimeZoneResolver.iana_for('Nowhere')
  end
end
