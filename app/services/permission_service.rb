# A helper for more human-readable logic clauses to be used in permissions
class PermissionService < Service
  def self.user_has_fewer_owned_universes_than_plan_limit?(user:)
    # Premium bought in the app has no universe limit, like the Premium plan
    return true if store_premium?(user: user)

    user.universes.count < (user.active_billing_plans.map(&:universe_limit).max || 5)
  end

  # Premium bought in the mobile app through Google Play / the App Store (RevenueCatService)
  def self.store_premium?(user:)
    user.store_subscriptions.any?(&:active?)
  end

  def self.user_owns_content?(user:, content:)
    content.user && user && content.try(:user_id) == user.try(:id)
  end

  def self.user_owns_any_containing_universe?(user:, content:)
    content.respond_to?(:universe) && content.universe.present? && user_owns_content?(user: user, content: content.universe)
  end

  def self.user_can_contribute_to_universe?(user:, universe:)
    user.present? && user.contributable_universes.pluck(:id).include?(universe.id)
  end

  def self.content_is_public?(content:)
    content.respond_to?(:privacy) && content.privacy == 'public'
  end

  def self.content_is_in_a_public_universe?(content:)
    content.respond_to?(:universe) && content.universe.present? && self.content_is_public?(content: content.universe)
  end

  # Whether anyone at all can view this, however it got that way
  def self.content_is_publicly_visible?(content:)
    content.try(:public_content?) || content_is_public?(content: content)
  end

  def self.user_can_contribute_to_containing_universe?(user:, content:)
    # Early return if no user is provided
    return false if user.nil?
    
    # Special case for attribute-related content
    return true if [AttributeCategory, AttributeField, Attribute].include?(content.class) #todo audit this

    # Handle cases where content might not have a universe_id
    return false if content.universe_id.nil?

    # Check if user can contribute to this universe
    return true if user.respond_to?(:contributable_universe_ids) && user.contributable_universe_ids.include?(content.universe_id)
    return true if user.respond_to?(:universes) && user.universes.pluck(:id).include?(content.universe_id)

    return false
  end

  def self.content_has_no_containing_universe?(content:)
    content.universe.nil?
  end

  def self.user_is_on_premium_plan?(user:)
    user.on_premium_plan?
  end

  def self.billing_plan_allows_core_content?(user:)
    active_billing_plans = user.active_billing_plans
    active_billing_plans.empty? || active_billing_plans.any?(&:allows_core_content)
  end

  def self.billing_plan_allows_extended_content?(user:)
    # todo remove second clause will billing plans are fixed
    #user.active_billing_plans.any?(&:allows_extended_content) ||
    BillingPlan::PREMIUM_IDS.include?(user.selected_billing_plan_id) || store_premium?(user: user)
  end

  def self.user_can_collaborate_in_universe_that_allows_extended_content?(user:)
    user.contributable_universes.any? do |universe|
      universe.user.on_premium_plan?
#      billing_plan_allows_extended_content?(user: universe.user) || user_has_active_promotion_for_this_content_type(user: universe.user, content_type: Universe)
    end
  end

  def self.billing_plan_allows_collective_content?(user:)
    #user.active_billing_plans.any?(&:allows_collective_content) ||
    BillingPlan::PREMIUM_IDS.include?(user.selected_billing_plan_id) || store_premium?(user: user)
  end

  def self.user_can_collaborate_in_universe_that_allows_collective_content?(user:)
    user.contributable_universes.any? do |universe|
      universe.user.on_premium_plan?
#      billing_plan_allows_collective_content?(user: universe.user) || user_has_active_promotion_for_this_content_type(user: universe.user, content_type: Universe)
    end
  end

  # Universes this user contributes to (but doesn't own) whose owner has Premium.
  # Contributors without Premium of their own can make Premium pages there.
  def self.shared_premium_universe_ids(user:)
    user.contributable_universes.includes(:user).select do |universe|
      universe.user_id != user.id && universe.user.present? && universe.user.on_premium_plan?
    end.map(&:id)
  end

  # The universes a new page of this type may be created in: nil when it can go
  # anywhere, or a list of universe ids when the user can only create it thanks
  # to someone else's Premium universe they contribute to.
  def self.universe_ids_allowed_for_new_page(user:, content_type:)
    content_type_name = content_type.is_a?(Class) ? content_type.name : content_type.to_s
    return nil unless Rails.application.config.content_types[:premium].map(&:name).include?(content_type_name)
    return nil if user.on_premium_plan?
    return nil if user_has_active_promotion_for_this_content_type(user: user, content_type: content_type_name)

    shared_premium_universe_ids(user: user)
  end

  # Moving a page into another universe. Contributors who can only make this
  # page type thanks to a shared Premium universe can't move such a page out of
  # a universe they don't own, except into another shared Premium universe.
  def self.user_can_move_page_to_universe?(user:, content:, universe_id:)
    universe_id = universe_id.presence && universe_id.to_i
    return true if universe_id == content.universe_id

    allowed = universe_ids_allowed_for_new_page(user: user, content_type: content.class)
    return true if allowed.nil?
    return true if content.universe_id.nil? || content.universe.nil? || content.universe.user_id == user.id

    allowed.include?(universe_id)
  end

  def self.user_has_active_promotion_for_this_content_type(user:, content_type:)
    user.active_promotions.pluck(:content_type).include?(content_type)
  end

end
