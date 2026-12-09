##
# a person using the Notebook.ai web application. Owns all other content.
class User < ApplicationRecord
  acts_as_paranoid

  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable and :omniauthable
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :trackable, :validatable,
         :omniauthable, omniauth_providers: [:google_oauth2, :discord]

  include HasContent
  include Authority::UserAbilities

  validates :username, 
    uniqueness: { case_sensitive: false },
    allow_nil: true,
    allow_blank: true,
    length: { maximum: 40 },
    format: /\A[A-Za-z0-9\-_\$\+\!\*]+\z/,
  if: Proc.new { |user| user.username_changed?}
  
  validates :forums_badge_text,
    allow_nil: true,
    allow_blank: true,
    length: { maximum: 20 },
  if: Proc.new { |user| user.forums_badge_text_changed? }

  validates :time_zone, inclusion: { in: ActiveSupport::TimeZone.all.map(&:name) }, allow_nil: false

  has_many :folders
  has_many :subscriptions, dependent: :destroy
  has_many :billing_plans, through: :subscriptions
  def on_premium_plan?
    # Use Ruby filtering on eager-loaded promotions to avoid N+1 queries
    BillingPlan::PREMIUM_IDS.include?(self.selected_billing_plan_id) || promotions.any?(&:active?)
  end
  has_many :promotions, dependent: :destroy
  has_many :paypal_invoices
  has_many :page_unlock_promo_codes, through: :paypal_invoices

  has_many :image_uploads, dependent: :destroy
  has_many :basil_commissions, dependent: :destroy

  has_many :contributors, dependent: :destroy

  has_many :user_authentications, dependent: :destroy

  # Providers that guarantee verified email addresses, so an OAuth login can
  # be safely matched to an existing account by email alone. (Both strategy
  # gems only fill in info.email when the provider says it's verified, and
  # leave it nil otherwise.)
  EMAIL_VERIFIED_OAUTH_PROVIDERS = %w(google_oauth2 discord).freeze

  # Set when from_omniauth creates a brand-new account, so callers can run
  # new-account onboarding. (previously_new_record? can't be used for this:
  # after_create hooks like initialize_secure_code update the row again,
  # which resets it.)
  attr_accessor :new_oauth_signup

  # Finds (or creates) the user for an OmniAuth callback. Returns a persisted
  # user with the authentication linked, or an unpersisted user (with errors)
  # when account creation fails (e.g. the provider sent no email).
  def self.from_omniauth(auth)
    authentication = UserAuthentication.find_by(provider: auth.provider, uid: auth.uid)
    if authentication
      return authentication.user if authentication.user

      # The linked account was deleted (users are soft-deleted, so the row can
      # outlive it). Drop the stale link and treat this as a fresh login.
      authentication.destroy
    end

    email = auth.info.email&.downcase
    user  = nil

    if email.present? && EMAIL_VERIFIED_OAUTH_PROVIDERS.include?(auth.provider.to_s)
      user = User.find_by(email: email)
    end

    if user.nil?
      user = User.new(
        email:                      email,
        name:                       auth.info.name,
        password:                   Devise.friendly_token[0, 20],
        password_automatically_set: true
      )
      user.new_oauth_signup = user.save
    end

    user.user_authentications.create(provider: auth.provider, uid: auth.uid) if user.persisted?
    user
  end

  # True when the user signed up through OAuth and has never chosen their own
  # password (so their only way into the account is a linked provider).
  def oauth_only?
    password_automatically_set? && user_authentications.any?
  end

  # Once a user sets a real password (e.g. through the reset-password email),
  # they're no longer dependent on their linked providers to log in.
  after_update :clear_password_automatically_set, if: :saved_change_to_encrypted_password?
  def clear_password_automatically_set
    update_column(:password_automatically_set, false) if password_automatically_set?
  end

  has_one :referral_code, dependent: :destroy
  has_many :referrals, foreign_key: :referrer_id, dependent: :destroy
  def referrer
    referral = Referral.find_by(referred_id: self.id)
    referral.referrer unless referral.nil?
  end

  has_many :user_followings,              dependent: :destroy
  has_many :followed_users, -> { distinct }, through: :user_followings, source: :followed_user
  has_many :inverse_user_followings, class_name: 'UserFollowing', foreign_key: :followed_user_id, dependent: :destroy
  has_many :followed_by_users, -> { distinct }, through: :inverse_user_followings, source: :user
  def followed_by?(user)
    UserFollowing.exists?(user_id: user.id, followed_user_id: self.id)
  end

  has_many :user_blockings,               dependent: :destroy
  has_many :blocked_users,                through: :user_blockings, source: :blocked_user
  def blocked_by_users
    @cached_blocked_by_users ||= User.joins(:user_blockings).where(user_blockings: { blocked_user_id: self.id })
  end
  def blocked_by?(user)
    return false if user.nil?
    # Use a memoized set of the blocking user's blocked IDs to avoid N+1 queries
    # when checking many users against the same current_user (e.g. forum topics).
    user.blocked_user_ids_set.include?(self.id)
  end
  def blocked_user_ids_set
    @blocked_user_ids_set ||= user_blockings.pluck(:blocked_user_id).to_set
  end

  has_many :content_page_shares,           dependent: :destroy
  has_many :content_page_share_followings, dependent: :destroy
  has_many :content_page_share_reports,    dependent: :destroy
  has_many :share_comments,                dependent: :destroy

  has_many :page_collections,              dependent: :destroy
  has_many :page_collection_submissions,   dependent: :destroy
  def published_in_page_collections
    ids = page_collection_submissions.accepted.pluck(:page_collection_id)
    @published_in_page_collections ||= PageCollection.where(id: ids)
  end
  has_many :page_collection_followings,    dependent: :destroy
  has_many :followed_page_collections,     through: :page_collection_followings, source: :page_collection
  has_many :page_collection_reports,       dependent: :destroy

  has_many :votes,                         dependent: :destroy
  has_many :raffle_entries,                dependent: :destroy

  has_many :content_change_events,         dependent: :destroy
  has_many :page_tags,                     dependent: :destroy

  has_many :user_content_type_activators,  dependent: :destroy

  has_many :api_keys,                      dependent: :destroy

  has_many :notifications,                 dependent: :destroy
  has_many :notice_dismissals,             dependent: :destroy

  has_many :word_count_updates,            dependent: :destroy
  has_many :writing_goals,                 dependent: :destroy

  has_many :page_settings_overrides,       dependent: :destroy
  has_one_attached :avatar
  validates :avatar, attached: false,
    content_type: {
      in: ['image/png', 'image/jpeg', 'image/gif'],
      message: 'must be a PNG, JPG, JPEG, or GIF'
    },
    dimension: { 
      width: { max: 1000 },
      height: { max: 1000 }, 
      message: 'must be smaller than 1000x1000 pixels'
    },
    size: { 
      less_than: 500.kilobytes, 
      message: "can't be larger than 500KB"
    }

  has_many :application_integrations

  def my_universe_ids
    @cached_universe_ids ||= universes.pluck(:id)
  end

  def contributable_universes
    @cached_user_contributable_universes ||= Universe.where(id: contributable_universe_ids)
  end

  def contributable_universe_ids
    # TODO: email confirmation needs to happen for data safety / privacy (only verified emails)
    @contributable_universe_ids ||= Contributor.where('email = ? OR user_id = ?', self.email, self.id).pluck(:universe_id)
    @contributable_universe_ids +=  Contributor.where(universe_id: my_universe_ids).pluck(:universe_id)

    @contributable_universe_ids.uniq
  end

  # TODO: rename this to #{content_type}_shared_with_me
  Rails.application.config.content_types[:all_non_universe].each do |content_type|
    pluralized_content_type = content_type.name.downcase.pluralize
    define_method "contributable_#{pluralized_content_type}" do
      content_type.where(universe_id: contributable_universe_ids)
                  .where.not(user_id: self.id)
    end
  end

  # TODO: rename this to the more descriptive name contributable_#{content_type} (except currently in use lol)
  # returns all content of that type that a user can edit/contribute to, even if it's not owned by the user
  Rails.application.config.content_types[:all_non_universe].each do |content_type|
    pluralized_content_type = content_type.name.downcase.pluralize
    define_method "linkable_#{pluralized_content_type}" do
      # We append [0] to the ID list here in case both sets are empty, since IN () is invalid syntax but IN(0) is [and has the same result]
      content_type.where("""
        universe_id IN (#{(my_universe_ids + contributable_universe_ids + [-1]).uniq.join(',')})
          OR
        (universe_id IS NULL AND user_id = #{self.id.to_i})
      """).where(archived_at: nil)
    end
  end

  def linkable_documents
    Document.where("""
      universe_id IN (#{(my_universe_ids + contributable_universe_ids + [-1]).uniq.join(',')})
        OR
      (universe_id IS NULL AND user_id = #{self.id.to_i})
    """).where(archived_at: nil).includes([:user])
  end

  def linkable_timelines
    Timeline.where("""
      universe_id IN (#{(my_universe_ids + contributable_universe_ids + [-1]).uniq.join(',')})
        OR
      (universe_id IS NULL AND user_id = #{self.id.to_i})
    """).where(archived_at: nil)
  end

  has_many :documents, dependent: :destroy
  has_many :books, dependent: :destroy

  after_create :initialize_stripe_customer, unless: -> { Rails.env == 'test' }
  after_create :initialize_referral_code
  after_create :initialize_secure_code
  after_create :initialize_content_type_activators
  after_create :follow_andrew # <3

  # TODO we should do this, but we need to figure out how to make it fast first
  # after_create :initialize_categories_and_fields

  def createable_content_types
    Rails.application.config.content_types[:all].select { |c| can_create? c }
  end

  # Returns the current date in the user's configured timezone
  def current_date_in_time_zone
    Time.current.in_time_zone(time_zone).to_date
  end

  def words_written_today
    WordCountUpdate.words_written_on_date(self, current_date_in_time_zone)
  end

  def current_writing_goals
    writing_goals.current
  end

  # Deprecated: use current_writing_goals instead
  def current_writing_goal
    writing_goals.current.first
  end

  # Returns the user's daily word goal: the maximum of all active writing goals
  # that have started, or a default of 1,000 words if there are none or all
  # goals have nil/0 values. Words written before a goal starts don't count
  # toward it, so an upcoming goal doesn't set today's target.
  DEFAULT_DAILY_WORD_GOAL = 1000
  def daily_word_goal
    goals = current_writing_goals.where('start_date <= ?', current_date_in_time_zone)
    return DEFAULT_DAILY_WORD_GOAL if goals.empty?

    calculated = goals.map(&:daily_goal).compact.max
    calculated.to_i > 0 ? calculated : DEFAULT_DAILY_WORD_GOAL
  end

  # as_json creates a hash structure, which you then pass to ActiveSupport::json.encode to actually encode the object as a JSON string.
  # This is different from to_json, which  converts it straight to an escaped JSON string,
  # which is undesireable in a case like this, when we want to modify it
  def as_json(options={})
    options[:except] ||= blacklisted_attributes
    super(options)
  end

  # Returns this object as an escaped JSON string
  def to_json(options={})
    options[:except] ||= blacklisted_attributes
    super(options)
  end

  def to_xml(options={})
    options[:except] ||= blacklisted_attributes
    super(options)
  end

  def name
    self[:name].blank? && self.persisted? ? 'Anonymous author' : self[:name]
  end

  def image_url(size: 80)
    if avatar.attached? # manually-uploaded avatar
      Rails.application.routes.url_helpers.rails_representation_url(avatar.variant(resize_to_fill: [size, size]).processed, only_path: true)
    else # otherwise, grab the default from Gravatar for this email address
      gravatar_fallback_url(size: size)
    end
  rescue ActiveStorage::FileNotFoundError
    gravatar_fallback_url(size: size)
  rescue ImageProcessing::Error
    gravatar_fallback_url(size: size)
  end

  def gravatar_fallback_url(size: 80)
    require 'digest/md5' # todo do we actually need to require this all the time?
    email_md5 = Digest::MD5.hexdigest(email.downcase)
    "https://www.gravatar.com/avatar/#{email_md5}?d=identicon&s=#{size}".html_safe
  end


  # TODO these (3) can probably all be scopes on the related object, no?
  def active_subscriptions
    subscriptions
      .where('start_date < ?', Time.now)
      .where('end_date > ?',   Time.now)
  end

  def active_billing_plans
    billing_plan_ids = active_subscriptions.pluck(:billing_plan_id)
    BillingPlan.where(id: billing_plan_ids).uniq
  end

  def active_promotions
    promotions.active
  end

  def active_promo_codes
    @cached_active_promo_codes ||= PageUnlockPromoCode.where(id: active_promotions.pluck(:page_unlock_promo_code_id))
  end

  def initialize_stripe_customer
    if self.stripe_customer_id.nil?
      unless Rails.env.test?
        customer_data = Stripe::Customer.create(email: self.email)

        self.stripe_customer_id = customer_data.id
        self.save

        # If we're creating this Customer in Stripe for the first time, we should also associate them with the free tier.
        # This goes through SubscriptionService so it obeys the same
        # one-subscription-per-customer invariant as every other code path, and
        # can't leave a brand new user with a parallel subscription.
        SubscriptionService.sync_stripe_subscriptions_to_plan(self, 'starter')
      else
        # In test environment, just set a dummy customer ID
        self.stripe_customer_id = 'test_customer_id'
        self.save
      end
    end

    self.stripe_customer_id
  end

  def initialize_referral_code
    ReferralCode.create(user: self, code: SecureRandom.uuid)
  end

  def initialize_secure_code
    update(secure_code: SecureRandom.uuid) unless secure_code.present?
  end

  def initialize_content_type_activators
    to_activate = Rails.application.config.content_types[:always_on] + Rails.application.config.content_types[:default_on]

    to_activate.uniq.each do |content_type|
      user_content_type_activators.create(content_type: content_type.name)
    end
  end

  def follow_andrew
    andrew = User.find_by(id: 5)
    return unless andrew.present?

    followed_users << andrew
    save
  end

  def update_without_password(params, *options)
    if params[:password].blank?
      params.delete(:password)
      params.delete(:password_confirmation) if params[:password_confirmation].blank?
    end

    if params[:username].blank?
      params.delete(:username)
    end

    result = update(params, *options)
    clean_up_passwords
    result
  end

  def display_name
    username = self.username.present? ? "@#{self.username}" : nil
    username ||= self.name.present? ? self.name : nil
    username ||= 'Anonymous Author'

    username
  end
  def forum_username
    display_name
  end

  def self.from_api_key(key)
    found_key = ApiKey.includes(:user).find_by(key: key)
    return nil unless found_key.present?

    found_key.user
  end

  def profile_url
    if self.username.present?
      Rails.application.routes.url_helpers.profile_by_username_path(username: self.username)
    else
      Rails.application.routes.url_helpers.user_path(id: self.id)
    end
  end

  def self.icon
    'person'
  end

  def self.color
    'green bg-green-600'
  end

  def self.text_color
    'green-text text-green-600'
  end

  def favorite_page_type_color
    return User.color unless favorite_page_type? && Rails.application.config.content_types[:all].map(&:name).include?(favorite_page_type)
    
    favorite_page_type.constantize.color
  end

  def favorite_page_type_icon
    return User.icon unless favorite_page_type? && Rails.application.config.content_types[:all].map(&:name).include?(favorite_page_type)
    
    favorite_page_type.constantize.icon
  end

  private

  # Attributes that are non-public, and should be blacklisted from any public
  # export (ex. in the JSON api, or SEO meta info about the user)
  def blacklisted_attributes
    [
      :password_digest,
      :old_password,
      :encrypted_password,
      :reset_password_token,
      :email
    ]
  end
end
