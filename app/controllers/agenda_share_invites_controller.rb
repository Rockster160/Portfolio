# The invites onto shared calendars waiting on whoever is signed in, listed at
# the top of the Agenda's settings page. Accepting puts the calendar in with
# their others; ignoring drops the invite. See AgendaShareInvite.
class AgendaShareInvitesController < ApplicationController
  before_action :authorize_user
  before_action :set_invite

  def accept
    @invite.accept!
    redirect_to(manage_agenda_path, notice: "#{@invite.agenda.name} is on your calendars now")
  end

  def ignore
    @invite.ignore!
    redirect_to(manage_agenda_path)
  end

  private

  def set_invite
    @invite = current_user.agenda_share_invites.find(params[:id])
  end
end
