# Sends the push notifications ForumPushNotifier queues, through Expo's push service
# (https://docs.expo.dev/push-notifications/sending-notifications/). Tokens Expo says are no
# longer registered are forgotten.
class ForumPushJob < ApplicationJob
  queue_as :default

  EXPO_PUSH_URL = 'https://exp.host/--/api/v2/push/send'.freeze
  BATCH_SIZE    = 100

  def perform(kind, post_id, user_ids)
    post = kind == 'private_post' ? Thredded::PrivatePost.find_by(id: post_id) : Thredded::Post.find_by(id: post_id)
    return if post.nil? || post.postable.nil?

    messages = PushDevice.where(user_id: user_ids).includes(:user).filter_map do |device|
      next if device.user.nil?
      next if post.user && post.user.blocked_by?(device.user)

      message_for(kind, post, device)
    end
    messages.each_slice(BATCH_SIZE) { |batch| deliver(batch) }
  end

  def self.message_body(post)
    text = post.content.to_s
                .gsub(/\[\[(\w+)-(\w[\w-]*)\]\]/, '')
                .gsub(/^>.*$/, '')
                .gsub(/[*_~`#>\[\]()!]|==|\^/, '')
                .squish
    text.truncate(140)
  end

  private

  def message_for(kind, post, device)
    author = post.user&.display_name || 'Someone'
    title  = post.postable.title.to_s.truncate(80)
    if kind == 'private_post'
      heading = "#{author} in \"#{title}\""
      data    = { type: 'message', conversation_id: post.postable_id, post_id: post.id }
    else
      heading = mentions?(post, device.user) ? "#{author} mentioned you in \"#{title}\"" : "#{author} replied in \"#{title}\""
      data    = { type: 'reply', topic_id: post.postable_id, post_id: post.id }
    end

    {
      to:    device.token,
      title: heading,
      body:  self.class.message_body(post),
      sound: 'default',
      data:  data,
      channelId: 'forum'
    }
  end

  def mentions?(post, user)
    names = [user.username].compact.reject(&:blank?)
    names.any? { |name| post.content.to_s.match?(/(?:^|[\s>])@"?#{Regexp.escape(name)}"?(?![\w-])/i) }
  end

  def deliver(messages)
    uri  = URI(EXPO_PUSH_URL)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl      = true
    http.open_timeout = 5
    http.read_timeout = 15
    request = Net::HTTP::Post.new(uri.path, 'Content-Type' => 'application/json', 'Accept' => 'application/json')
    request.body = messages.to_json
    response = http.request(request)
    return unless response.is_a?(Net::HTTPSuccess)

    tickets = JSON.parse(response.body)['data'] || []
    tickets.each_with_index do |ticket, index|
      next unless ticket['status'] == 'error' && ticket.dig('details', 'error') == 'DeviceNotRegistered'

      PushDevice.where(token: messages[index][:to]).delete_all
    end
  rescue StandardError => e
    Rails.logger.warn("[ForumPushJob] #{e.class}: #{e.message}")
  end
end
