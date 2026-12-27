# A calendar's People page: who is on it and where each of them stands, and,
# for whoever manages it, adding someone by email or username, changing what
# they can do, sending their invites again, getting them into the iPhone
# app's TestFlight, and the sign-up link anyone can join with. Taking someone
# off and handing the calendar over are its owner's alone, and anyone can take
# themselves off. Every change answers with the list drawn again, which the
# page swaps in. See AgendaMembers.
class AgendaPeopleController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user
  before_action :set_agenda
  before_action :require_manager!, except: [:index, :destroy]
  before_action :set_share, only: [:update, :destroy, :resend, :transfer, :testflight]

  rescue_from AgendaMembers::Refused, ActiveRecord::RecordInvalid, with: :refused

  # Opening the page catches up anyone who has accepted Apple's team email since.
  def index
    @can_manage = manager?
    AgendaTestflightWorker.perform_async if @can_manage && waiting_on_apple?
  end

  # A contact picked from the search, or the email or username typed.
  def create
    who = params[:address]
    who = current_user.contacts.find(params[:contact_id]) if params[:contact_id].present?
    added = members.add!(who, permission: permission_param)
    render_list(notice: added_notice(added))
  end

  def update
    members.change!(@share, permission_param)
    render_list
  end

  # Leaving answers with nothing: the page is theirs to see no longer.
  def destroy
    leaving = @share.user_id == current_user.id
    return head(:forbidden) unless leaving || manager?

    members.remove!(@share)
    return head(:no_content) if leaving

    render_list
  end

  def resend
    members.welcome!(@share)
    render_list(notice: "Sent again to #{members.label(@share.user)}")
  end

  def transfer
    name = members.label(@share.user)
    joining = @share.user.invited?
    members.transfer!(@share)
    return render_list(notice: "#{@agenda.name} becomes #{name}'s once they join") if joining

    render_list(notice: "#{@agenda.name} is #{members.label(@agenda.user)}'s now")
  end

  def withdraw
    invite = @agenda.agenda_share_invites.find(params[:invite_id])
    members.withdraw!(invite)
    render_list(notice: "Took back #{members.label(invite.user)}'s invite")
  end

  # The sign-up link, or a new one in place of it, so the old one stops working.
  def link
    renewing = @agenda.join_token.present?
    @agenda.renew_join_token!
    return render_list(notice: "Made a new sign-up link. The old one doesn't work anymore") if renewing

    render_list(notice: "Made a sign-up link")
  end

  def unlink
    @agenda.join_link_off!
    render_list(notice: "Turned the sign-up link off")
  end

  def testflight
    return head(:forbidden) unless current_user.admin?

    members.testflight!(@share)
    render_list(notice: "Adding #{members.label(@share.user)} to TestFlight")
  end

  private

  def members = AgendaMembers.new(@agenda, by: current_user)

  def manager? = AgendaMembers.manageable_by?(@agenda, current_user)

  def waiting_on_apple?
    current_user.admin? && @agenda.agenda_shares.exists?(testflight_state: :team_invited)
  end

  # Their own calendar first, for a name they share with one shared to them.
  def set_agenda
    slug = params[:agenda_id].to_s
    agenda = current_user.agendas.find_by(parameterized_name: slug)
    agenda ||= current_user.accessible_agendas.find_by(parameterized_name: slug)
    raise ActionController::RoutingError, "Not Found" if agenda.nil?

    @agenda = agenda
  end

  def require_manager!
    head :forbidden unless manager?
  end

  def set_share
    @share = @agenda.agenda_shares.find(params[:id])
  end

  def permission_param
    raw = params[:permission].to_s
    AgendaShare.permissions.key?(raw) ? raw : :editor
  end

  def added_notice(added)
    name = members.label(added.user)
    if added.is_a?(AgendaShareInvite)
      return "#{name} is already invited" unless added.previously_new_record?

      return "Invited #{name}. #{@agenda.name} shows for them once they accept"
    end
    share = added
    return "#{name} is already on #{@agenda.name}" unless share.previously_new_record?
    return "Added #{name}" if share.user.email.blank?

    "Added #{name} and emailed them"
  end

  def render_list(notice: nil, status: :ok)
    @can_manage = manager?
    @agenda.reload
    render(
      partial: "agenda_people/list",
      formats: [:html],
      locals:  { agenda: @agenda, can_manage: @can_manage, notice: notice },
      status:  status,
    )
  end

  def refused(error)
    message = error.message
    message = error.record.errors.full_messages.to_sentence if error.is_a?(ActiveRecord::RecordInvalid)
    render_list(notice: message, status: :unprocessable_entity)
  end
end
