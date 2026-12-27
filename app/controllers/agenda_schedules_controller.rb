class AgendaSchedulesController < ApplicationController
  include ExternalAgendaGuard

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_schedule, only: [:update, :destroy]
  before_action :authorize_schedule_edit!, only: [:update, :destroy]
  before_action -> { refuse_external_write!(@schedule&.agenda) }, only: [:update, :destroy]
  before_action -> { require_feature!(:invoke) }, only: [:create, :update], if: -> {
    ::AgendaItem.invocation_kind?(params.dig(:agenda_schedule, :kind)) && !@schedule&.invocation?
  }

  def create
    target = resolve_target_agenda(params.dig(:agenda_schedule, :agenda_id))
    return render json: { errors: ["Agenda not found"] }, status: :not_found if target.blank?

    refuse_external_write!(target)
    return if performed?

    # The same save sent again, its answer having been lost on the way.
    mutation_id = params.dig(:agenda_schedule, :client_mutation_id).presence&.to_s
    if mutation_id
      @schedule = target.agenda_schedules.find_by("metadata ->> 'client_mutation_id' = ?", mutation_id)
      return render json: { id: @schedule.id } if @schedule
    end

    attrs = schedule_params.except(:agenda_id)
    # Same rule as agenda_items#create: zero the arrive-early prefill only
    # for a NON-BLANK non-travelable location (Zoom URLs, "online", phone
    # numbers — anything AddressBook.non_travelable? catches). Otherwise every
    # recurring Zoom standup would carry a 5-minute phantom pre-travel band.
    # A blank location keeps the 5-minute default so it persists if the user
    # adds a place later.
    location = attrs[:location].to_s.strip
    zero_arrive_early = (
      attrs[:arrive_early_minutes].present? &&
      location.present? &&
      ::AddressBook.non_travelable?(location)
    )
    attrs[:arrive_early_minutes] = 0 if zero_arrive_early
    @schedule = target.agenda_schedules.new(attrs)
    @schedule.metadata = @schedule.metadata.merge(client_mutation_id: mutation_id) if mutation_id

    if @schedule.save
      remind!(@schedule)
      target.broadcast!
      notify_others!(@schedule, target)
      render json: { id: @schedule.id }
    else
      render json: { errors: @schedule.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def update
    new_agenda_id = schedule_params[:agenda_id]
    moved = new_agenda_id.present? && new_agenda_id.to_i != @schedule.agenda_id
    if moved
      refuse_external_write!(resolve_target_agenda(new_agenda_id))
      return if performed?
    end

    if @schedule.update(schedule_params.except(:agenda_id))
      if moved
        old_agenda = @schedule.agenda
        target = resolve_target_agenda(new_agenda_id)
        if target
          @schedule.update!(agenda_id: target.id)
          # Intentional callback skip: broadcast_agenda_change! would fire
          # once per item — we fan out a single Agenda.broadcast_changes!
          # below instead.
          @schedule.agenda_items.update_all(agenda_id: target.id) # rubocop:disable Rails/SkipsModelValidations
          Agenda.broadcast_changes!([old_agenda, target])
        end
      end
      @schedule.regenerate_future!
      @schedule.agenda.broadcast! unless moved
      render json: { id: @schedule.id }
    else
      render json: { errors: @schedule.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def destroy
    owning_agenda = @schedule.agenda
    @schedule.destroy
    owning_agenda.broadcast!
    head :no_content
  end

  private

  def set_schedule
    @schedule = AgendaSchedule
      .where(agenda_id: current_user.accessible_agendas.select(:id))
      .find_by(id: params[:id])
    raise ActiveRecord::RecordNotFound if @schedule.blank?
  end

  def authorize_schedule_edit!
    return if @schedule.agenda.editable_by?(current_user)

    head :forbidden
  end

  def resolve_target_agenda(agenda_id_or_slug)
    return nil if agenda_id_or_slug.blank?

    scope = current_user.editable_agendas
    scope.find_by(id: agenda_id_or_slug) || scope.by_param(agenda_id_or_slug).first
  end

  # The maker's own reminders for the whole series, when they aren't their default.
  def remind!(schedule)
    return unless params.key?(:reminder_minutes)

    AgendaReminder.create!(
      user:            current_user,
      agenda_schedule: schedule,
      minutes:         params[:reminder_minutes],
    )
  end

  # Mirror of AgendaItemsController#notify_others! for a freshly-created
  # recurring event.
  def notify_others!(schedule, agenda)
    return unless ActiveModel::Type::Boolean.new.cast(params.dig(:agenda_schedule, :notify_others))
    return unless schedule&.persisted?
    return unless agenda&.shared_with_others?(current_user)

    AgendaNotifyOthersWorker.perform_async("AgendaSchedule", schedule.id, current_user.id, "created")
  end

  def schedule_params
    params.require(:agenda_schedule).permit(
      :agenda_id,
      :name,
      :kind,
      :color,
      :start_time,
      :duration_minutes,
      :starts_on,
      :until_on,
      :occurrence_count,
      :notes,
      :location,
      :invocation_expression,
      :all_day,
      :arrive_early_minutes,
      :travel_by,
      recurrence: [:freq, :interval, :unit, :by_set_pos, { by_day: [], by_month_day: [], excluded_dates: [] }],
    )
  end
end
