class ContributorsController < ApplicationController
  before_action :authenticate_user!
  
  def create
    universe = Universe.find(params[:universe_id])
    
    # Check if the current user is the owner of the universe
    unless universe.user_id == current_user.id
      redirect_to edit_universe_path(universe, anchor: 'contributors'), alert: 'Only the universe owner can add contributors.'
      return
    end
    
    email = params[:contributor][:email]&.downcase
    
    # Check if this email is already a contributor
    if universe.contributors.exists?(email: email)
      redirect_to edit_universe_path(universe, anchor: 'contributors'), alert: 'This user is already a contributor.'
      return
    end
    
    # Use the ContributorService to handle the invitation
    ContributorService.invite_contributor_to_universe(universe: universe, email: email)
    
    redirect_to edit_universe_path(universe, anchor: 'contributors'), notice: 'Contributor invitation sent!'
  rescue StandardError => e
    redirect_to edit_universe_path(universe, anchor: 'contributors'), alert: 'Failed to add contributor. Please try again.'
  end
  
  # Send a pending invite's email again, with a fresh link
  def resend
    contributor = Contributor.find(params[:id])
    universe = contributor.universe

    unless universe.user_id == current_user.id
      return redirect_to(universe, alert: "You don't have permission to do that.")
    end

    if contributor.pending?
      ContributorService.send_invite_email_to(contributor: contributor)
      flash[:notice] = "Invitation sent again to #{contributor.email}."
    else
      flash[:notice] = "That invitation has already been accepted."
    end

    redirect_to edit_universe_path(universe, anchor: 'contributors'), status: 303
  end

  def destroy
    contributor = Contributor.find(params[:id])
    relevant_universe = Universe.find(contributor.universe_id)

    # Only the universe's owner can remove someone, though contributors can always leave
    unless relevant_universe.user_id == current_user.id || contributor.user_id == current_user.id
      return redirect_to(relevant_universe, alert: "You don't have permission to remove that contributor.")
    end

    user = contributor.user
    ContributorService.remove_contributor(contributor: contributor)
    #todo send "you've been removed as a contributor" email

    # Set a flash message for feedback
    if user.present? && user.id == current_user.id
      # User removed themselves
      flash[:notice] = "You have left the universe '#{relevant_universe.name}'"
    else
      # Owner removed a contributor
      flash[:notice] = "Contributor removed successfully"
    end

    # A 303 status is required here so the browser doesn't redirect with a DELETE action
    # https://stackoverflow.com/questions/14598703/rails-redirect-after-delete-using-delete-instead-of-get
    # Redirect back to the universe edit page with contributors anchor
    redirect_to edit_universe_path(relevant_universe, anchor: 'contributors'), status: 303
  end
end
