# Opening the link in a contributor invite email. The link carries a signed
# token (Contributor#invite_token); the invite is only tied to an account here,
# once someone signed in opens it and accepts.
class ContributorInvitesController < ApplicationController
  before_action :authenticate_user!
  before_action :find_invite

  def show
    @page_title = "Universe invitation"
  end

  def accept
    if @invite.accept!(current_user)
      redirect_to universe_path(@invite.universe), notice: "You're now a contributor to #{@invite.universe.name}."
    else
      redirect_to root_path, alert: invalid_invite_message
    end
  end

  private

  def find_invite
    @invite = Contributor.pending_invite_for_token(params[:token])
    return redirect_to(root_path, alert: invalid_invite_message) if @invite.nil? || @invite.universe.nil?

    universe = @invite.universe
    if universe.user_id == current_user.id
      redirect_to edit_universe_path(universe, anchor: 'contributors'), notice: "That's an invitation you sent for your own universe."
    elsif Contributor.exists?(universe_id: universe.id, user_id: current_user.id)
      redirect_to universe_path(universe), notice: "You're already a contributor to this universe."
    end
  end

  def invalid_invite_message
    "That invitation link has expired or already been used. Ask the universe's owner to send a new one."
  end
end
