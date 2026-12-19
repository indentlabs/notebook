# Other authorizers should subclass this one
class ApplicationAuthorizer < Authority::Authorizer
  # Signed-out visitors are checked as nil: call page.readable_by?(current_user)
  # rather than building a stand-in User. An unsaved User has no id, which
  # matches every row whose user_id is empty (contributor invites nobody has
  # accepted yet, pages without an owner), so each page-level check treats one
  # as signed out too.
  module TreatUnsavedUsersAsSignedOut
    %i[readable_by? updatable_by? deletable_by?].each do |check|
      define_method(check) do |user, *args|
        super(ApplicationAuthorizer.signed_in_user(user), *args)
      end
    end
  end

  def self.signed_in_user(user)
    user unless user.nil? || user.try(:id).nil?
  end

  def self.inherited(subclass)
    super
    subclass.prepend(TreatUnsavedUsersAsSignedOut)
  end

  # Any class method from Authority::Authorizer that isn't overridden
  # will call its authorizer's default method.
  #
  # @param [Symbol] adjective; example: `:creatable`
  # @param [Object] user - whatever represents the current user in your app
  # @return [Boolean]
  def self.default(adjective, user)
    # 'Whitelist' strategy for security: anything not explicitly allowed is
    # considered forbidden.
    false
  end
end
