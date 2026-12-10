class Contributor < ApplicationRecord
  belongs_to :universe
  belongs_to :user, optional: true

  INVITE_TOKEN_PURPOSE = :contributor_invite
  INVITE_TOKEN_EXPIRY  = 30.days

  scope :pending, -> { where(user_id: nil) }

  def pending?
    user_id.nil?
  end

  # A signed link token for this invite. It names the invite and the address it
  # was sent to, expires, and stops working once the invite has been accepted.
  def invite_token
    self.class.invite_verifier.generate(
      [id, email.to_s.downcase],
      purpose:    INVITE_TOKEN_PURPOSE,
      expires_in: INVITE_TOKEN_EXPIRY
    )
  end

  # The pending invite a token was made for, or nil.
  def self.pending_invite_for_token(token)
    return nil if token.blank? || !token.is_a?(String)

    contributor_id, email = invite_verifier.verified(token, purpose: INVITE_TOKEN_PURPOSE)
    return nil if contributor_id.nil?

    invite = pending.find_by(id: contributor_id)
    return nil unless invite && invite.email.to_s.downcase == email

    invite
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
    nil
  end

  def self.invite_verifier
    Rails.application.message_verifier(INVITE_TOKEN_PURPOSE)
  end

  # Ties a pending invite to the user who opened its link. Returns false if the
  # invite was already used.
  def accept!(accepting_user)
    with_lock do
      return false unless pending?

      update!(user: accepting_user)
    end
    true
  end
end
