# How much one token or connected app used the API and MCP server on one day (UTC), for the
# usage counter under Settings > API tokens and the daily limits below.
#
# Short bursts are limited separately, per token, by rack-attack (config/initializers/rack_attack.rb).
class ApiUsageDay < ApplicationRecord
  belongs_to :user
  belongs_to :api_key, optional: true
  belongs_to :oauth_application, class_name: 'Doorkeeper::Application', optional: true

  BURST_LIMIT   = Rack::Attack::API_TOKEN_LIMIT  # requests per BURST_PERIOD per token (config/initializers/rack_attack.rb)
  BURST_PERIOD  = Rack::Attack::API_TOKEN_PERIOD
  DAILY_REQUESTS = 10_000      # requests per day per token or connected app
  DAILY_WRITES   = 1_000       # pages and documents created or changed per day per token or app

  class LimitReached < StandardError
    attr_reader :retry_after

    def initialize(message, retry_after)
      super(message)
      @retry_after = retry_after
    end
  end

  def self.today
    Time.now.utc.to_date
  end

  def self.seconds_until_reset
    (Time.now.utc.end_of_day - Time.now.utc).ceil + 1
  end

  def self.for(credential)
    attributes = {
      user_id: credential.user.id, connection_key: credential.connection_key, day: today
    }
    find_by(attributes) || create!(attributes.merge(api_key: credential.api_key, oauth_application: credential.oauth_application))
  rescue ActiveRecord::RecordNotUnique
    find_by!(attributes)
  end

  # Counts a request, or raises LimitReached if today's allowance is used up
  def self.track_request!(credential)
    usage = self.for(credential)
    if usage.requests >= DAILY_REQUESTS
      raise LimitReached.new(
        "This connection has made #{DAILY_REQUESTS.to_fs(:delimited)} requests today, the daily limit. " \
        "It resets at midnight UTC, in #{reset_in_words}.", seconds_until_reset)
    end

    update_counters(usage.id, requests: 1)
  end

  # Counts a change (create or update), or raises LimitReached
  def self.track_write!(credential)
    usage = self.for(credential)
    if usage.writes >= DAILY_WRITES
      raise LimitReached.new(
        "This connection has made #{DAILY_WRITES.to_fs(:delimited)} changes today, the daily limit for changes. " \
        "Reading still works. Changes are possible again at midnight UTC, in #{reset_in_words}.", seconds_until_reset)
    end

    update_counters(usage.id, writes: 1)
  end

  def self.reset_in_words
    ActionController::Base.helpers.distance_of_time_in_words(Time.now.utc, Time.now.utc.end_of_day + 1)
  end

  # { connection_key => { today: {requests:, writes:}, month: {requests:, writes:} } } for a user's settings page
  def self.summary_for(user)
    rows = where(user_id: user.id).where('day >= ?', today - 29)
    rows.group_by(&:connection_key).transform_values do |days|
      todays = days.detect { |d| d.day == today }
      {
        today: { requests: todays&.requests.to_i, writes: todays&.writes.to_i },
        month: { requests: days.sum(&:requests), writes: days.sum(&:writes) }
      }
    end
  end
end
