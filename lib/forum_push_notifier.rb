# Thredded notifier (see Thredded.notifiers in config/initializers/thredded.rb) that sends push
# notifications to the Notebook.ai mobile app: replies in followed topics (posting in a topic or
# being @-mentioned in it follows it), and new private messages. People turn it on and off with
# the rest of their forum notification settings, on the website or in the app.
class ForumPushNotifier
  def key
    'mobile_push'
  end

  def human_name
    'Push notifications in the Notebook.ai app'
  end

  def new_post(post, users)
    user_ids = users.map(&:id)
    return if user_ids.empty? || !PushDevice.where(user_id: user_ids).exists?

    ForumPushJob.perform_later('post', post.id, user_ids)
  end

  def new_private_post(post, users)
    user_ids = users.map(&:id)
    return if user_ids.empty? || !PushDevice.where(user_id: user_ids).exists?

    ForumPushJob.perform_later('private_post', post.id, user_ids)
  end
end
