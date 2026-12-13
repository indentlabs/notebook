class CollaborationMailer < ApplicationMailer
  # invite_token is set when the address has no account yet: the email then
  # links to a page where the invite can be accepted after signing up or in.
  # Without it, the address's account has already been added.
  def contributor_invitation(inviter, invite_email, universe, invite_token = nil)
    @inviter = inviter
    @universe = universe
    @invite_token = invite_token

    mail(
      to: invite_email,
      subject: "#{@inviter.name} requested your help collaborating on Notebook.ai."
    )
  end
end
