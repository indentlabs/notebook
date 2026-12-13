class RegistrationsController < Devise::RegistrationsController
  after_action :add_account, only: [:create]
  after_action :attach_avatar, only: [:update]

  prepend_before_action :authenticate_scope!, only: [:edit, :update, :destroy, :password, :preferences, :more_actions]
  before_action :set_navbar_actions, only: [:edit, :update, :preferences, :more_actions]
  before_action :set_navbar_color, only: [:edit, :update, :preferences, :more_actions]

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

  # Same as Devise's, except a failed update goes back to the settings page it
  # came from (the password page for password changes) with its errors.
  def update
    self.resource = resource_class.to_adapter.get!(send(:"current_#{resource_name}").to_key)
    prev_unconfirmed_email = resource.unconfirmed_email

    if update_resource(resource, account_update_params)
      set_flash_message_for_update(resource, prev_unconfirmed_email)
      bypass_sign_in resource, scope: resource_name if sign_in_after_change_password?

      respond_with resource, location: after_update_path_for(resource)
    else
      clean_up_passwords resource
      set_minimum_password_length
      @sidenav_expansion = 'my account'

      if account_update_params[:password].present?
        @page_title = "Change Password"
        render :password, status: :unprocessable_entity
      else
        @page_title = "My settings"
        render :edit, status: :unprocessable_entity
      end
    end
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
      :community_features_enabled, :private_profile, :time_zone, :current_password
    )
  end

  # Changing the account's email or password needs the current password.
  # Everything else on the settings pages can be saved without it.
  def update_resource(resource, params)
    params = params.to_h.with_indifferent_access
    params.delete(:username) if params[:username].blank?
    # Saving the time zone setting is picking it: the account stops following its devices
    params[:time_zone_chosen_at] = Time.current if params.key?(:time_zone)

    if changes_sign_in_details?(resource, params)
      resource.update_with_password(params)
    else
      resource.update_without_password(params.except(:current_password))
    end
  end

  def changes_sign_in_details?(resource, params)
    return true if params[:password].present?
    return false unless params.key?(:email)

    params[:email].to_s.strip.downcase != resource.email.to_s.downcase
  end

  def after_update_path_for(resource)
    local_return_path(request.referrer) || edit_user_registration_path(resource)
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
    # Pending universe contributor invites are not tied to new accounts by email
    # address: the invite email links to ContributorInvitesController, and
    # Devise returns there after sign-up.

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
