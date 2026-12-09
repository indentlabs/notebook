require 'test_helper'
require 'open3'

# The browser-side half of keeping writing days at the writer's midnight
# (app/javascript/utils/timezone.js, used by the time-zone-check and timezone-detector controllers)
class TimeZoneJsTest < ActiveSupport::TestCase
  test "time zone helpers compare day boundaries and name zones" do
    node = ENV.fetch('NODE', 'node')
    skip 'node is not installed' unless system(node, '--version', out: File::NULL, err: File::NULL)

    Dir.mktmpdir do |dir|
      # The file is an ES module; node only treats .mjs files as one without a package.json
      module_path = File.join(dir, 'timezone.mjs')
      FileUtils.cp(Rails.root.join('app/javascript/utils/timezone.js'), module_path)

      script = <<~JS
        const tz = await import(#{module_path.to_json});
        const jan = new Date(Date.UTC(2026, 0, 15)), jul = new Date(Date.UTC(2026, 6, 15));
        console.log(JSON.stringify({
          torontoIsNewYork: tz.sameDayBoundaries('America/Toronto', 'America/New_York', jan),
          tokyoIsLosAngeles: tz.sameDayBoundaries('Asia/Tokyo', 'America/Los_Angeles', jan),
          londonIsUtc: tz.sameDayBoundaries('Europe/London', 'Etc/UTC', jan),
          calcuttaIsKolkata: tz.sameDayBoundaries('Asia/Calcutta', 'Asia/Kolkata', jan),
          unknownZone: tz.sameDayBoundaries('Mars/Olympus_Mons', 'Etc/UTC', jan),
          kolkataOffset: tz.offsetMinutes('Asia/Kolkata', jan),
          londonSummerOffset: tz.offsetMinutes('Europe/London', jul),
          tokyoName: tz.describeTimeZone('Asia/Tokyo', jan)
        }));
      JS
      output, status = Open3.capture2(node, '--input-type=module', '-e', script)
      assert status.success?, "node failed: #{output}"

      result = JSON.parse(output)
      assert result['torontoIsNewYork']
      refute result['tokyoIsLosAngeles']
      refute result['londonIsUtc'], 'London is an hour ahead of UTC in summer'
      assert result['calcuttaIsKolkata']
      assert result['unknownZone'], "a zone that can't be read must not trigger anything"
      assert_equal 330, result['kolkataOffset']
      assert_equal 60, result['londonSummerOffset']
      assert_equal 'Japan Standard Time', result['tokyoName']
    end
  end
end
