class RegistrationsController < Devise::RegistrationsController
  after_action :add_account, only: [:create]
  after_action :attach_avatar, only: [:update]

  prepend_before_action :authenticate_scope!, only: [:edit, :update, :destroy, :password, :preferences, :more_actions]
  before_action :set_navbar_actions, only: [:edit, :preferences, :more_actions]
  before_action :set_navbar_color, only: [:edit, :preferences, :more_actions]

  layout :determine_layout

  def determine_layout
    if action_name.in?(['new', 'create'])
      'tailwind/landing'
    else
      'application'
    end
  end

  def new
    super
    
    if params[:referral]
      session[:referral] = params[:referral]
    end
  end

  def edit
    @sidenav_expansion = 'my account'

    @page_title = "My settings"
  end

  def preferences
    @sidenav_expansion = 'my account'

    @page_title = "My preferences"
  end

  def more_actions
    @sidenav_expansion = 'my account'

    @page_title = "More settings"
  end
  
  def password
    @sidenav_expansion = 'my account'
    
    @page_title = "Change Password"
    
    # Set the resource for the form
    self.resource = current_user
  end

  private

  def sign_up_params
    permitted = params.require(:user).permit(:name, :email, :password, :password_confirmation, :email_updates)

    # New accounts start in the time zone of the device they sign up on (the form sends it), so
    # their writing days end at their own midnight from the start
    device_zone = TimeZoneResolver.rails_name_for(params.dig(:user, :device_time_zone))
    device_zone ? permitted.merge(time_zone: device_zone) : permitted
  end

  def account_update_params
    params.require(:user).permit(
      :name, :email, :username, :password, :password_confirmation, :email_updates,
      :bio, :favorite_genre, :favorite_author, :interests, :age, :location, :gender, :forums_badge_text,
      :keyboard_shortcuts_preference, :avatar, :favorite_book, :website, :inspirations, :other_names,
      :favorite_quote, :occupation, :favorite_page_type, :dark_mode_enabled, :notification_updates,
      :community_features_enabled, :private_profile, :time_zone
    )
  end

  def update_resource(resource, params)
    # Saving the time zone setting is picking it: the account stops following its devices
    params = params.merge(time_zone_chosen_at: Time.current) if params.key?(:time_zone)
    resource.update_without_password(params)
  end

  def after_update_path_for(resource)
    request.referrer || edit_user_registration_path(resource)
  end

  def set_navbar_color
    @navbar_color = '#000000'
  end

  def set_navbar_actions
    @navbar_actions = [{
      label: "About you",
      href: edit_user_registration_path
    }, {
      label: "Preferences",
      href: user_preferences_path(current_user)
    }, {
      label: "More...",
      href: user_more_actions_path(current_user)
    }]
  end

  protected

  def add_account
    # Tie any universe contributor invites with this email to this user
    if resource.persisted?
      potential_contributor_records = Contributor.where(email: resource.email.downcase, user_id: nil)
      
      if potential_contributor_records.any? 
        potential_contributor_records.update_all(user_id: resource.id)
        
        # Create a notification letting the user know about each collaboration!
        potential_contributor_records.each do |contributorship|
          resource.notifications.create(
            message_html:     "<div>You have been added as a contributor to the <span class='#{Universe.text_color}'>#{contributorship.universe.name}</span> universe.</div>",
            icon:             Universe.icon,
            icon_color:       Universe.color,
            happened_at:      DateTime.current,
            passthrough_link: Rails.application.routes.url_helpers.universe_path(contributorship.universe),
            reference_code:   'contributor-added'
          )
        end
      end
    end

    # If the user was created in the last 60 seconds, report it to Slack
    if resource.persisted?
      if params[:user].key? :referral_code
        referral_code = ReferralCode.where(code: params[:user][:referral_code]).first

        Referral.create(
          referrer_id: referral_code.user.id,
          referred_id: resource.id,
          associated_code_id: referral_code.id
        ) if referral_code.present?
      end
    end
  end

  def attach_avatar
    return unless account_update_params.key?('avatar')

    current_user.avatar.purge
    current_user.avatar.attach(account_update_params.fetch('avatar', nil))
  end

  def report_new_account_to_slack resource
    return unless Rails.env == 'production'
    slack_hook = ENV['SLACK_HOOK']
    return unless slack_hook

    notifier = Slack::Notifier.new slack_hook,
      channel: '#analytics',
      username: 'tristan'

    notifier.ping "User signed up! :tada: Author #{resource.name} (#{resource.email.split('@').first}@...) :tada: Total authors now: #{User.count} :tada:"
  end
end
