#!/usr/bin/env ruby
# Compares two runs of the route smoke test, to see whether a change (usually
# a gem update) changed what any page serves, not just whether pages 500.
#
#   # On the old Gemfile.lock:
#   SMOKE_SNAPSHOT_DIR=tmp/smoke/before bin/rails test test/smoke/route_smoke_test.rb
#   # Again, to learn which pages differ between identical runs:
#   SMOKE_SNAPSHOT_DIR=tmp/smoke/before2 bin/rails test test/smoke/route_smoke_test.rb
#   # On the new Gemfile.lock:
#   SMOKE_SNAPSHOT_DIR=tmp/smoke/after bin/rails test test/smoke/route_smoke_test.rb
#
#   ruby script/compare_smoke_snapshots.rb tmp/smoke/before tmp/smoke/after [tmp/smoke/before2]
#
# Tokens that change on every request (CSRF tokens, nonces, timestamps) are
# blanked out first. Pages that also differ between the two "before" runs are
# reported separately as noisy, so they don't hide real changes.
#
# Exits 1 if any page's status, redirect or body changed.
require 'find'
require 'open3'
require 'tmpdir'

before_dir, after_dir, noise_dir = ARGV
abort "usage: #{$PROGRAM_NAME} BEFORE_DIR AFTER_DIR [SECOND_BEFORE_DIR]" unless before_dir && after_dir

def snapshots(dir)
  files = {}
  Find.find(dir) { |path| files[path.delete_prefix("#{dir}/")] = path if path.end_with?('.txt') }
  files
end

def normalize(text)
  text
    .gsub(/(name="csrf-token" content=")[^"]*/, '\1~')
    .gsub(/(name="authenticity_token"(?: [\w-]+="[^"]*")* value=")[^"]*/, '\1~')
    .gsub(/(value=")[^"]*("(?: [\w-]+="[^"]*")* name="authenticity_token")/, '\1~\2')
    .gsub(/(nonce=")[^"]*/, '\1~')
    .gsub(/\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(?:\.\d+)?(?:Z| ?[+-]\d\d:?\d\d| UTC)?/, '<time>')
    .gsub(/\b(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d\d \w{3} \d{4} \d\d:\d\d:\d\d [+-]\d{4}/, '<time>')
    .gsub(/\b(?:January|February|March|April|May|June|July|August|September|October|November|December) \d{1,2}, \d{4}(?: at \d{1,2}:\d\d ?[AP]M)?/, '<time>')
    .gsub(/\b\d{10,13}\b/, '<epoch>')
    .gsub(/\b(?:less than a minute|about \d+ \w+|\d+ (?:seconds?|minutes?|hours?)|a minute)( ago)?\b/, '<ago>')
end

def read(path)
  normalize(File.read(path, encoding: 'UTF-8').scrub)
end

def diff(a, b, limit: 40)
  Dir.mktmpdir do |tmp|
    File.write("#{tmp}/before", a)
    File.write("#{tmp}/after", b)
    out, = Open3.capture2('diff', '-u', '--label', 'before', '--label', 'after', "#{tmp}/before", "#{tmp}/after")
    lines = out.lines
    lines.size > limit ? lines.first(limit).join + "    ... #{lines.size - limit} more diff lines\n" : out
  end
end

before = snapshots(before_dir)
after  = snapshots(after_dir)
noise  = noise_dir ? snapshots(noise_dir) : {}

missing = before.keys - after.keys
added   = after.keys - before.keys
changed = []
noisy   = []

(before.keys & after.keys).sort.each do |name|
  a = read(before[name])
  b = read(after[name])
  next if a == b

  if noise[name] && read(noise[name]) != a
    noisy << name
  else
    changed << [name, diff(a, b)]
  end
end

puts "Compared #{before.size} page snapshots."
puts "\nOnly in #{before_dir}: #{missing.size}", missing.map { |n| "  #{n}" } if missing.any?
puts "\nOnly in #{after_dir}: #{added.size}", added.map { |n| "  #{n}" } if added.any?
if noisy.any?
  puts "\nDiffer between identical runs too, so not compared (#{noisy.size}):"
  puts noisy.map { |n| "  #{n}" }
end
if changed.any?
  puts "\nChanged (#{changed.size}):"
  changed.each { |name, d| puts "\n== #{name}\n#{d}" }
else
  puts "\nNo page changed."
end

exit(changed.any? || missing.any? || added.any? ? 1 : 0)
