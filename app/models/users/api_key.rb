# A personal access token that lets a user's own tools (scripts, Claude Code, other MCP
# clients) call the Notebook.ai API as them.
#
# Only a SHA-256 digest of the token is stored. The plaintext is available from
# #plaintext_token right after creation, is shown to the user once, and can't be recovered.
class ApiKey < ApplicationRecord
  TOKEN_PREFIX     = 'nbk_'.freeze
  SCOPES           = %w(read write).freeze
  MAX_ACTIVE_PER_USER = 25

  belongs_to :user
  has_many :api_requests
  has_many :api_activities, dependent: :delete_all
  has_many :api_usage_days, dependent: :delete_all

  scope :active, -> { where(revoked_at: nil).where.not(token_digest: nil) }

  validates :name,   presence: true, length: { maximum: 100 }
  validates :scopes, inclusion: { in: ['read', 'read write'], message: 'must be read or read write' }
  validate  :under_active_token_limit, on: :create

  before_validation :normalize_scopes
  before_validation :generate_token, on: :create

  attr_reader :plaintext_token

  # The ApiKey for a presented token, or nil if it's unknown, revoked, or its owner is gone.
  def self.authenticate(raw_token)
    return nil unless raw_token.is_a?(String) && raw_token.start_with?(TOKEN_PREFIX)

    api_key = active.includes(:user).find_by(token_digest: digest(raw_token))
    return nil if api_key.nil? || api_key.user.nil?

    api_key.record_use!
    api_key
  end

  def self.digest(raw_token)
    Digest::SHA256.hexdigest(raw_token)
  end

  def scope_list
    scopes.to_s.split
  end

  def allows?(scope)
    scope_list.include?(scope.to_s)
  end

  def universe_scope_object
    UniverseScope.parse(universe_scope)
  end

  def revoked?
    revoked_at.present?
  end

  def revoke!
    update!(revoked_at: Time.current) unless revoked?
  end

  # Saved at most once a minute so a busy agent doesn't write on every request.
  def record_use!
    return if last_used_at.present? && last_used_at > 1.minute.ago

    update_column(:last_used_at, Time.current)
  end

  private

  def generate_token
    return if token_digest.present?

    @plaintext_token  = TOKEN_PREFIX + SecureRandom.base58(40)
    self.token_digest = self.class.digest(@plaintext_token)
    self.token_hint   = @plaintext_token.last(4)
  end

  def normalize_scopes
    list = Array(scopes.is_a?(String) ? scopes.split : scopes).map(&:to_s) & SCOPES
    list |= ['read']
    self.scopes = SCOPES.select { |s| list.include?(s) }.join(' ')
  end

  def under_active_token_limit
    return if user.nil?
    return if user.api_keys.active.count < MAX_ACTIVE_PER_USER

    errors.add(:base, "You can have at most #{MAX_ACTIVE_PER_USER} active tokens. Revoke one you no longer use first.")
  end
end
