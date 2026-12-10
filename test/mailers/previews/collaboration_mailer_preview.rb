# Preview all emails at http://localhost:3000/rails/mailers/collaboration_mailer
class CollaborationMailerPreview < ActionMailer::Preview
  # For an address with no account yet
  def contributor_invitation
    invite = Contributor.pending.first || Contributor.new(id: 0, email: 'invitee@example.com', universe: Universe.first)

    CollaborationMailer.contributor_invitation(User.first, invite.email, Universe.first, invite.invite_token)
  end

  # For an address whose account was added straight away
  def contributor_added
    CollaborationMailer.contributor_invitation(User.first, 'invitee@example.com', Universe.first)
  end
end
