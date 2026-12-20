# Tells the moderators' Discord channel that someone reported a forum post or private message,
# with their reason. Reported forum posts are also in the moderation queue.
class NotifyDiscordOfForumReportJob < ApplicationJob
  require 'discordrb/webhooks'

  queue_as :low_priority

  def perform(report_id)
    report = ForumReport.find_by(id: report_id)
    return if report.nil? || report.reportable.nil?

    webhook_url = ENV.fetch('DISCORD_MODERATION_WEBHOOK', '').freeze
    return if webhook_url.blank?

    item     = report.reportable
    message  = item.is_a?(Thredded::PrivatePost)
    author   = item.user ? item.user.display_name : 'a deleted user'
    reporter = report.user.display_name
    where    = message ? 'a private message' : "**#{item.messageboard.name}**"
    url      = if message
                 "https://www.notebook.ai/forum/private-posts/#{item.id}"
               else
                 "https://www.notebook.ai/forum/admin/moderation"
               end

    Discordrb::Webhooks::Client.new(url: webhook_url).execute do |builder|
      builder.content = "**#{reporter}** reported a post by **#{author}** in #{where}"
      builder.add_embed do |embed|
        embed.title       = item.postable.title.to_s.truncate(200)
        embed.description = [item.content.to_s.truncate(140), ("Reason: #{report.reason.truncate(300)}" if report.reason.present?)].compact.join("\n\n")
        embed.timestamp   = Time.now
        embed.url         = url
        embed.colour      = 15158332
      end
    end
  end
end
