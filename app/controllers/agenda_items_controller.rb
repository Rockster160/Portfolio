class AgendaItemsController < ApplicationController
  include AgendaItemJson
  include AgendaInvocationGuard
  include KeepsExcludedDates
  include AnswersWhenGone

  # Raised by any mirror-to-Google helper that fails in a way the user
  # needs to know about (PATCH/INSERT/DELETE rejected, instance not
  # resolvable, etc.). Caught at the top of every action; the local row
  # is left untouched and the user sees the message instead of a silent
  # divergence between our view and Google's.
  GoogleSyncFailed = ::GoogleCalendar::ItemMirror::Failed

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_item, only: [:update, :destroy]
  before_action :authorize_item_edit!, only: [:update, :destroy]
  before_action :reject_stale_client_mutation!, only: [:update, :destroy]
  before_action -> {
    guard_invocation!(
      current: @item,
      target:  resolve_target_agenda(params.dig(:agenda_item, :agenda_id)) || @item&.agenda,
      changes: [params[:agenda_item], params[:agenda_schedule]],
    )
  }, only: [:create, :update]

  rescue_from GoogleSyncFailed, with: :render_google_sync_failed
  rescue_from ::Emails::InviteReply::Undeliverable, with: :render_invite_reply_failed
  rescue_from ActiveRecord::RecordInvalid, with: :render_invalid

  def create
    target = resolve_target_agenda(params.dig(:agenda_item, :agenda_id))
    return render json: { errors: ["Agenda not found"] }, status: :not_found if target.blank?

    # Idempotency: if the FE retries (offline queue, double-tap, two tabs)
    # the same client_mutation_id, return the row we already created
    # instead of duplicating. The unique partial index on agenda_items
    # makes a concurrent retry safe even if both reach the controller.
    mutation_id = client_mutation_id
    if mutation_id.present?
      existing = already_saved(mutation_id)
      return render_already_saved(existing) if existing
    end

    if target.managed_externally? && item_params[:kind].to_s != "event"
      return render json: { errors: ["Only events can be added to a Google calendar."] }, status: :unprocessable_entity
    end

    base_attrs = item_params.except(:agenda_id)
    base_attrs[:client_mutation_id] = mutation_id if mutation_id.present?
    # The add-modal prefills `arrive_early_minutes` to a sensible default (5).
    # Zero it ONLY for a NON-BLANK non-travelable location (a Zoom/Meet/Teams
    # URL, "online", "tbd", a phone number, etc.) — "be there 5 minutes early"
    # is nonsense there, and we don't want a phantom pre-travel band on every
    # Zoom call. A BLANK location keeps the default: the user may add a place
    # later, and the 5-minute buffer should persist unless they change it.
    location = base_attrs[:location].to_s.strip
    zero_arrive_early = (
      base_attrs[:arrive_early_minutes].present? &&
      location.present? &&
      ::AddressBook.non_travelable?(location)
    )
    base_attrs[:arrive_early_minutes] = 0 if zero_arrive_early
    with_agenda_write_lock(target) {
      # The same save can have been waiting on the lock ahead of this one.
      existing = already_saved(mutation_id) if mutation_id.present?
      next render_already_saved(existing) if existing

      if target.managed_externally?
        # Mirror to Google FIRST. If it fails, we never touch the local
        # table — the user sees the error and nothing has diverged.
        _local_attrs, google_attrs = ::GoogleCalendar::EventWriter.translate(
          base_attrs.except(:client_mutation_id),
          zone: target.user.timezone,
        )
        response = ::GoogleCalendar::ItemMirror.insert!(target, google_attrs)
        external_attrs = {
          external_uid:        response[:id],
          external_etag:       response[:etag],
          external_updated_at: ::Time.current,
        }
        @item = target.agenda_items.new(base_attrs.merge(external_attrs))
      else
        @item = target.agenda_items.new(base_attrs)
      end

      if @item.save
        target.broadcast!
        render json: agenda_item_json(@item)
      else
        render json: { errors: @item.errors.full_messages }, status: :unprocessable_entity
      end
    }
  rescue ActiveRecord::RecordNotUnique
    existing = already_saved(client_mutation_id)
    raise if existing.nil?

    render_already_saved(existing)
  end

  def update
    # Idempotency: if this exact mutation was already applied to this row
    # (FE retry after a network drop), short-circuit with the canonical
    # current row. Without this, a replayed PATCH would re-broadcast and
    # re-run after_commit hooks for a no-op.
    mutation_id = client_mutation_id
    if mutation_id.present? && @item.client_mutation_id == mutation_id
      render json: agenda_item_json(@item).merge(deduped: true)
      return
    end

    new_agenda_id = item_params[:agenda_id]
    moved = new_agenda_id.present? && new_agenda_id.to_i != @item.agenda_id
    target_agenda = moved ? resolve_target_agenda(new_agenda_id) : nil
    return render json: { errors: ["Agenda not found"] }, status: :not_found if moved && target_agenda.nil?

    landing_agenda = target_agenda || @item.agenda
    # Mirrors the create-time guard: Google calendars only hold events,
    # so refuse any update that would leave the row in a Google agenda
    # with a non-event kind (whether via in-place edit or cross-source move).
    if landing_agenda.managed_externally? && item_params[:kind].present? && item_params[:kind].to_s != "event"
      return render json: { errors: ["Only events can be added to a Google calendar."] }, status: :unprocessable_entity
    end

    with_agenda_write_lock(@item.agenda, target_agenda) {
      if completion_only_update?
        # Completion is intentionally local-only — Google has no "completed"
        # state. Materializes phantom occurrences as needed.
        materialize_with(completion_attrs)
      elsif status_only_update?
        materialize_with(item_params.to_h.symbolize_keys)
      elsif params[:agenda_schedule].present? && !@item.recurring?
        make_repeating!(target_agenda)
      elsif stops_repeating? && @item.recurring?
        stop_repeating!(target_agenda)
      elsif scope == :series && @item.recurring? && earlier_dates_coming?
        split_from_form!(moved: moved, target: target_agenda)
      elsif scope == :series && @item.recurring?
        apply_series_update!(moved: moved, target: target_agenda)
      elsif scope == :future && @item.recurring?
        apply_future_update!(moved: moved, target: target_agenda)
      else
        apply_occurrence_update!(moved: moved, target: target_agenda)
      end
      # `apply_series_update!` may have rendered a 422 for an unsupported
      # cross-source series move. Skip the trailing broadcast + render in
      # that case so we don't hit AbstractController::DoubleRenderError.
      next if performed?

      # Moves rely on AgendaItem#broadcast_agenda_change! to fan out to both
      # old + new agendas; in-place edits broadcast the one agenda here.
      # `@destroyed_item_ids` is populated by apply_future_update! when a
      # detached row is replaced by the tail series; the FE store is
      # upsert-only and needs the explicit display_id list to prune.
      @item.agenda.broadcast!(destroyed_item_ids: Array(@destroyed_item_ids)) unless moved
      render json: agenda_item_json(@item)
    }
  end

  def destroy
    owning_agenda = @item.agenda
    destroyed_ids = []
    with_agenda_write_lock(owning_agenda) {
      if scope == :series && @item.recurring?
        destroy_series!
      elsif @item.phantom?
        # Cancel upstream FIRST so a Google rejection doesn't leave the
        # local excluded_dates ahead of Google.
        ::GoogleCalendar::ItemMirror.cancel_occurrence!(@item) if owning_agenda.managed_externally?
        @item.agenda_schedule.add_excluded_date!(@item.occurrence_date)
      elsif @item.recurring?
        ::GoogleCalendar::ItemMirror.cancel_occurrence!(@item) if owning_agenda.managed_externally?
        @item.cancel_occurrence!
      else
        # Non-recurring: propagate the deletion upstream first, then
        # destroy locally so a Google failure leaves the row intact.
        # Capture the display_id BEFORE destroy so the broadcast can carry
        # it — the FE delta endpoint is upsert-only and can't tell the
        # store the row is gone otherwise.
        ::GoogleCalendar::ItemMirror.destroy!(@item) if owning_agenda.managed_externally? && @item.external_uid.present?
        destroyed_ids << @item.display_id
        @item.destroy
      end

      owning_agenda.broadcast!(destroyed_item_ids: destroyed_ids)
      head :no_content
    }
  end

  # RSVP to an invite. Two kinds reach this, and only the local half of the
  # work is shared: a Google-synced event patches the connected account's
  # responseStatus upstream (no email blast — `sendUpdates=none`), while an
  # invite that arrived as a .ics replies to the organizer by mail, which is
  # the only thing holding that event. Either way the answer is then mirrored
  # into AgendaItem.metadata.self_response.
  #
  # Phantoms are materialized + detached so the response applies to THIS
  # occurrence only — matches the per-occurrence editing model the rest of the
  # controller uses.
  RESPONSE_STATUSES = %w[accepted tentative declined needsAction].freeze

  def respond
    @item = AgendaItem.locate_for_user(params[:id], current_user)
    return head :not_found unless @item

    response_status = params[:response].to_s
    return render json: { errors: ["Unknown response."] }, status: :unprocessable_entity if RESPONSE_STATUSES.exclude?(response_status)

    invitation = @item.invitation_for(current_user)
    return respond_to_invitation(invitation, response_status) if invitation
    return head :not_found unless @item.agenda.editable_by?(current_user)
    return render json: { errors: ["Nothing to respond to on this event."] }, status: :unprocessable_entity unless respondable?(@item)

    with_agenda_write_lock(@item.agenda) {
      new_attendees = updated_attendees_for_self(response_status)
      instance_id = send_rsvp!(@item, new_attendees, response_status)
      apply_rsvp_locally!(@item, instance_id, new_attendees, response_status)

      @item.agenda.broadcast!
      render json: agenda_item_json(@item)
    }
  end

  # Server-side search across every accessible agenda's items. The client
  # already has the current visible-window (~30 days back → forever) in
  # `AgendaStore`, so it filters future/near-past hits locally; this
  # endpoint fills in the older-than-window tail. Results are capped at
  # 50, ordered newest-first.
  def search
    q      = params[:q].to_s.strip
    before = parse_search_before(params[:before])
    return render json: { items: [] } if q.blank?

    # `query` drops whatever scope it's called on, so who can see it goes on after.
    scope = AgendaItem.query(q).where(id: current_user.accessible_agenda_items.select(:id))
    scope = scope.preload(:agenda_schedule, agenda: :user, guests: :contact, invitations: [:user, :invited_by])
    scope = scope.where("start_at < ?", before) if before
    items = scope.order(start_at: :desc).limit(50)

    # `editable` mirrors the aggregate payload — the client decides whether a
    # hit gets the details modal's Edit / Follow up buttons off this flag, and
    # a hit that arrived here instead of from the store must answer the same.
    editable_ids = current_user.editable_agendas.pluck(:id).to_set
    render json: {
      items: items.map { |i|
        i.serialize(viewer: current_user).merge(editable: editable_ids.include?(i.agenda_id))
      },
    }
  end

  # Puts a date changed on its own back into its series: the series' date is
  # drawn again and the changed row goes. Google is changed first.
  def restore
    @item = AgendaItem.locate_for_user(params[:id], current_user, editable: true)
    return head :not_found unless @item
    return head :unprocessable_entity unless @item.detached? && @item.agenda_schedule.present?

    owning_agenda = @item.agenda
    with_agenda_write_lock(owning_agenda) {
      restore_on_google! if owning_agenda.managed_externally? && @item.external_uid.present?

      destroyed_id = @item.display_id
      AgendaOccurrence.reattach!(@item)
      owning_agenda.broadcast!(destroyed_item_ids: [destroyed_id])
      head :no_content
    }
  end

  private

  # A date of Google's own series goes back to what the series says. An event of its own there,
  # standing in for a date of a series kept here, comes off.
  def restore_on_google!
    mirror = ::GoogleCalendar::ItemMirror
    return mirror.restore_occurrence!(@item) if @item.agenda_schedule.external_uid.present?

    mirror.destroy!(@item)
  end

  def parse_search_before(raw)
    return nil if raw.blank?

    Time.zone.parse(raw.to_s)
  rescue ArgumentError
    nil
  end

  def set_item
    @item = AgendaItem.locate_for_user(params[:id], current_user)
    raise ActiveRecord::RecordNotFound if @item.blank?
  end

  def authorize_item_edit!
    return if @item.agenda.editable_by?(current_user)

    head :forbidden
  end

  def resolve_target_agenda(agenda_id_or_slug)
    return nil if agenda_id_or_slug.blank?

    scope = current_user.editable_agendas
    scope.find_by(id: agenda_id_or_slug) || scope.by_param(agenda_id_or_slug).first
  end

  # A 500 is retried by the app's queue, ahead of everything behind it. This can't get better.
  def render_invalid(error)
    render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  # ---- once <-> repeating -------------------------------------------------

  # "Never" picked in Repeats while editing a whole series.
  def stops_repeating?
    scope == :series && params.dig(:agenda_schedule, :recurrence, :freq).to_s == "never"
  end

  # A one-time event becomes the first date of a series, keeping its row and everything on it
  # (invites, reminders, guests). The row goes in as part of the new series rather than after it,
  # so materializing finds it there and doesn't write a second one for the same day.
  def make_repeating!(target)
    landing = target || @item.agenda
    return refuse_repeat_change! if @item.agenda.managed_externally? || landing.managed_externally?

    id = @item.display_id
    date = nil
    schedule = nil
    ActiveRecord::Base.transaction do
      @item.update!(item_params.except(:agenda_id).to_h.merge(agenda_id: landing.id))
      date = @item.occurrence_date
      schedule = landing.agenda_schedules.new(explicit_schedule_params)
      schedule.agenda_items << @item
      schedule.save!
    end
    # A day the rule doesn't land on isn't one of its dates, so the row goes.
    @destroyed_item_ids = [id] unless AgendaItem.exists?(@item.id)
    @item = resolve_item_after_series_update(schedule, date)
  end

  # This date stays as a one-time event with the edits made to it, the ones after it stop, and
  # the ones before are left as they were.
  def stop_repeating!(target)
    landing = target || @item.agenda
    return refuse_repeat_change! if @item.agenda.managed_externally? || landing.managed_externally?

    schedule = @item.agenda_schedule
    was_at = @item.original_start_at || @item.start_at
    attrs = item_params.except(:agenda_id).to_h.merge(
      agenda_id:          landing.id,
      agenda_schedule_id: nil,
      detached_at:        nil,
      original_start_at:  nil,
    )
    ActiveRecord::Base.transaction do
      @item.phantom? ? @item.materialize!(attrs) : @item.update!(attrs)
      schedule.cancel_from!(was_at)
    end
  end

  def refuse_repeat_change!
    render(
      json:   { errors: ["Whether a Google event repeats is changed in Google Calendar."] },
      status: :unprocessable_entity,
    )
  end

  # ---- series update ----------------------------------------------------

  # Applies a "this and all future" edit to a recurring series. If the
  # source agenda is Google-synced, also PATCHes the master event upstream
  # so the two views stay aligned.
  #
  # Cross-source SERIES moves (Google ↔ local for the whole series) are
  # disallowed — Google's recurrence rules don't round-trip cleanly through
  # our local schedule shape in every case. The UI gates against this; this
  # is the server-side enforcement.
  def apply_series_update!(moved:, target:)
    if moved && cross_source_move?(@item.agenda, target)
      return render(
        json:   { errors: ["Series moves between Google and local agendas aren't supported — move occurrences individually."] },
        status: :unprocessable_entity,
      )
    end

    schedule_attrs = params[:agenda_schedule].present? ? explicit_schedule_params : schedule_attrs_from_item_params
    # Apply locally first (the RRULE serializer reads from `sched.recurrence`),
    # then PATCH Google. If Google rejects, raise + the action's
    # `rescue_from` catches and renders. The local update is wrapped in a
    # transaction so a failed Google PATCH rolls it back.
    occurrence_date = @item.occurrence_date
    sched = @item.agenda_schedule
    schedule_attrs = keep_excluded_dates(schedule_attrs, sched)
    ActiveRecord::Base.transaction do
      sched.update!(schedule_attrs)
      sched.regenerate_future!
      ::GoogleCalendar::ItemMirror.series_update!(sched, schedule_attrs) if @item.agenda.managed_externally?
    end
    # `regenerate_future!` may have destroyed @item itself — re-resolve so
    # the action's trailing render has a row (real or phantom) to serialize.
    @item = resolve_item_after_series_update(sched, occurrence_date)
    apply_agenda_move!(target) if moved
  end

  # Splits a recurring series at @item's occurrence date: truncates the
  # original schedule so it ends the day before @item, then creates a new
  # tail schedule starting at @item's occurrence date with the new time and
  # duration. All later occurrences inherit the new time. Mirrors both
  # sides to Google when the agenda is externally managed (PATCH master
  # UNTIL + INSERT new master). Cross-source splits are refused for the
  # same reason as series moves.
  def apply_future_update!(moved:, target:)
    if moved && cross_source_move?(@item.agenda, target)
      return render(
        json:   { errors: ["\"This and following\" moves between Google and local agendas aren't supported — move occurrences individually."] },
        status: :unprocessable_entity,
      )
    end

    old_sched = @item.agenda_schedule
    return render(json: { errors: ["No recurrence schedule on this item."] }, status: :unprocessable_entity) if old_sched.blank?

    zone = ::ActiveSupport::TimeZone[@item.user.timezone] || Time.zone
    # For a detached row, the pattern anchor is the row's ORIGINAL
    # position in the parent series — `original_start_at` — not where it
    # currently sits. The current position was a one-off exception; the
    # cutoff + by_day shift apply against the parent's repeating slot,
    # which is the original date. A non-detached phantom/row uses its
    # own occurrence_date.
    old_date = (
      if @item.detached? && @item.original_start_at.present?
        @item.original_start_at.in_time_zone(zone).to_date
      else
        @item.occurrence_date
      end
    )
    # Edge case: the parent series has already been truncated past this
    # detached row's original date (e.g. a prior series-split). There's
    # no live series to walk forward — fall back to a plain occurrence
    # update instead of accidentally re-extending the parent's window.
    if @item.detached? && old_sched.until_on.present? && old_sched.until_on < old_date
      return apply_occurrence_update!(moved: moved, target: target)
    end

    new_start_at   = item_params[:start_at] || @item.start_at
    new_end_at     = item_params[:end_at] || @item.end_at
    new_date       = new_start_at.in_time_zone(zone).to_date
    owning_agenda  = @item.agenda
    landing_agenda = target || owning_agenda

    tail_sched = split_series!(
      old_sched: old_sched,
      landing:   landing_agenda,
      from:      old_date,
      to:        new_date,
      attrs:     tail_attrs(old_sched, old_date, new_date, new_start_at.in_time_zone(zone), new_end_at),
    )

    @item = resolve_item_after_series_update(tail_sched, new_date)
    if moved
      Agenda.broadcast_changes!(
        [owning_agenda, landing_agenda].uniq,
        destroyed_item_ids: Array(@destroyed_item_ids),
      )
    end
  end

  # The old series as it carries on from `new_date`. `starts_on` and `start_time` come from the new
  # occurrence, so a drag to another day shifts the pattern and not just the time.
  def tail_attrs(old_sched, old_date, new_date, local_start, new_end_at)
    {
      name:                  old_sched.name,
      kind:                  old_sched.kind,
      color:                 old_sched.color,
      duration_minutes:      ((new_end_at.to_i - local_start.to_i) / 60).clamp(1, nil),
      all_day:               old_sched.all_day,
      arrive_early_minutes:  old_sched.arrive_early_minutes,
      travel_by:             old_sched.travel_by,
      location:              old_sched.location,
      travel_nav_address:    old_sched.travel_nav_address,
      notes:                 old_sched.notes,
      invocation_expression: old_sched.invocation_expression,
      recurrence:            shift_recurrence(old_sched.recurrence_data, old_date, new_date),
      start_time:            format("%02d:%02d:00", local_start.hour, local_start.min),
      starts_on:             new_date,
      occurrence_count:      times_left(old_sched, old_date),
      until_on:              old_sched.until_on && [old_sched.until_on, new_date].max,
    }
  end

  # "This and following" from the form, on a date with earlier ones still to come: those stay as
  # they are, and the series carries on from this date with what the form says.
  def earlier_dates_coming?
    return false if params[:agenda_schedule].blank?

    schedule = @item.agenda_schedule
    today = Time.current.in_time_zone(@item.user.timezone).to_date
    coming = schedule.recurrence_rule.next_on_or_after(today)
    coming.present? && coming < @item.series_date
  end

  def split_from_form!(moved:, target:)
    landing = target || @item.agenda
    if moved && cross_source_move?(@item.agenda, target)
      return apply_series_update!(moved: moved, target: target)
    end

    owning = @item.agenda
    old_sched = @item.agenda_schedule
    from = @item.series_date
    to = (item_params[:start_at] || @item.start_at).in_time_zone(@item.user.timezone).to_date
    attrs = explicit_schedule_params.to_h.symbolize_keys.merge(starts_on: to)
    # The form counts the whole series. Left alone, only the rest of it carries on.
    if attrs[:occurrence_count].present? && attrs[:occurrence_count].to_i == old_sched.occurrence_count
      attrs[:occurrence_count] = times_left(old_sched, from)
    end

    tail = split_series!(old_sched: old_sched, landing: landing, from: from, to: to, attrs: attrs)
    @item = resolve_item_after_series_update(tail, to)
    Agenda.broadcast_changes!([owning, landing].uniq) if moved
  end

  def times_left(schedule, from)
    return if schedule.occurrence_count.blank?

    (schedule.occurrence_count - schedule.recurrence_rule.count_before(from)).clamp(1, nil)
  end

  # Ends `old_sched` the day before `from` and carries it on as a new series from `to`. What was on
  # the later dates goes with them: rows already written keep their invites, answers, guests and
  # reminders, dates deleted from the series stay deleted, and dates changed on their own stay as
  # they were changed.
  def split_series!(old_sched:, landing:, from:, to:, attrs:)
    zone = ::ActiveSupport::TimeZone[old_sched.user.timezone] || Time.zone
    tail = landing.agenda_schedules.new(attrs)
    # Where a date of the old series lands in the new one: moved along with this one, or left on
    # its own day when only one of several weekdays shifted.
    landing_date = ->(date) {
      [date + (to - from), date].uniq.find { |day| day >= to && tail.matches?(day) }
    }

    rows = old_sched.agenda_items.not_cancelled.where(start_at: from.in_time_zone(zone)..).order(:start_at)
    changed, regular = rows.where.not(id: @item.id).to_a.partition(&:detached?)
    dates = regular.index_with { |row| landing_date.call(row.occurrence_date) }
    dates = { @item => to }.merge(dates) if @item.persisted?
    dates = dates.compact.to_a.uniq(&:last)

    excluded = old_sched.excluded_dates.select { |date| date >= from }.filter_map(&landing_date)
    excluded -= [to]
    # A date changed on its own stands in for the one it came from, and has its new day to itself.
    excluded += changed.flat_map { |row|
      [row.start_at.in_time_zone(zone).to_date, landing_date.call(row.series_date)].compact
    }
    tail.recurrence = tail.recurrence_data.merge(excluded_dates: excluded.uniq.sort.map(&:iso8601)).to_h

    ActiveRecord::Base.transaction do
      # They go in with the new series, so drawing its dates finds these rows rather than writing
      # a second one beside each.
      dates.each { |row, date| tail.agenda_items << carried_row(row, tail, date) }
      tail.save!
      AgendaItem.where(id: changed.map(&:id)).update_all( # rubocop:disable Rails/SkipsModelValidations
        agenda_schedule_id: tail.id,
        updated_at:         Time.current,
      )
      old_sched.reminders.each { |reminder|
        tail.reminders.create!(user: reminder.user, minutes: reminder.minutes)
      }
      end_old_series!(old_sched, tail, landing, from)
    end
    tail
  end

  def carried_row(row, tail, date)
    row.assign_attributes(
      agenda:              tail.agenda,
      start_at:            tail.occurrence_start_at(date),
      end_at:              tail.occurrence_end_at(date),
      detached_at:         nil,
      original_start_at:   nil,
      external_uid:        nil,
      external_etag:       nil,
      external_updated_at: nil,
    )
    row
  end

  # Google gets the new series before the old one is ended, so a refusal of either leaves the
  # series whole.
  def end_old_series!(old_sched, tail, landing, from)
    google = landing.managed_externally?
    mirror_tail_schedule_insert_to_google!(landing, tail) if google
    old_sched.truncate_before!(from)
  rescue StandardError
    ::GoogleCalendar::ItemMirror.series_delete!(landing, tail.external_uid) if google && tail.external_uid.present?
    raise
  end

  # Rewrite the recurrence rule so it tracks the new anchor date. Shifts
  # apply to every shape we support:
  #   * weekly + by_day      → swap `old_date`'s weekday for `new_date`'s
  #   * monthly + by_month_day → swap `old_date.day` for `new_date.day`
  #   * monthly + by_set_pos + by_day → swap weekday AND week-of-month index
  #   * yearly               → starts_on anchors the month+day; no rewrite needed
  #   * custom unit=week     → swap by_day weekday (same as weekly)
  #   * custom unit=month    → same as monthly
  # excluded_dates are dropped here: split_series! carries them to the days they land on.
  def shift_recurrence(rule, old_date, new_date)
    rule = (rule || {}).with_indifferent_access
    rule.delete(:excluded_dates)
    return rule.to_h if old_date.nil? || new_date.nil? || old_date == new_date

    old_wkey = AgendaSchedule::WEEKDAY_KEYS[old_date.wday]
    new_wkey = AgendaSchedule::WEEKDAY_KEYS[new_date.wday]
    by_day = Array(rule[:by_day]).map { |k| k.to_s.downcase }
    if by_day.any?
      shifted = by_day.map { |k| k == old_wkey.to_s ? new_wkey.to_s : k }.uniq
      rule[:by_day] = shifted
    end

    by_md = Array(rule[:by_month_day]).map(&:to_i)
    if by_md.any?
      shifted_md = by_md.map { |d| d == old_date.day ? new_date.day : d }.uniq
      rule[:by_month_day] = shifted_md
    end

    if rule[:by_set_pos].present?
      rule[:by_set_pos] = week_of_month_index(new_date)
    end

    rule.to_h
  end

  # 1..4 for the first four weeks of the month; -1 for the last weekday
  # of the same kind (e.g. "last Friday"). Matches the convention used by
  # AgendaSchedule#matches_nth_weekday_of_month?.
  def week_of_month_index(date)
    return -1 if (date + 7).month != date.month

    ((date.day - 1) / 7) + 1
  end

  # INSERT a new recurring event upstream for the freshly-created tail
  # schedule. Captures the response uid/etag so subsequent edits can route
  # through GoogleCalendar::ItemMirror.
  def mirror_tail_schedule_insert_to_google!(agenda, sched)
    rrule_lines = ::GoogleCalendar::RRule.serialize(sched)
    body = {
      summary:     sched.name,
      location:    sched.location.presence,
      description: sched.notes.presence,
      **::GoogleCalendar::EventWriter.series_times(sched),
    }.compact
    body[:recurrence] = rrule_lines if rrule_lines.present?

    response = ::GoogleCalendar::ItemMirror.insert!(agenda, body)
    return unless response.is_a?(::Hash)

    sched.update!(
      external_uid:        response[:id],
      external_etag:       response[:etag],
      external_updated_at: response[:updated].present? ? Time.zone.parse(response[:updated].to_s) : ::Time.current,
    )
  end

  # Series move within the same source kind:
  #   * local → local: pure DB re-parent.
  #   * Google → Google (SAME account): call Google's events.move so the
  #     upstream master gets re-homed too; then re-parent locally.
  #   * Google → Google (DIFFERENT account): refuse — Google's move
  #     endpoint requires both calendars under the same OAuth identity.
  #     Cross-account would require delete + recreate of the entire
  #     series, which would lose Google-side instance overrides.
  def apply_agenda_move!(target)
    return unless target

    sched = @item.agenda_schedule
    old_agenda = sched.agenda

    if old_agenda.managed_externally? && target.managed_externally?
      if old_agenda.google_account_id != target.google_account_id
        raise GoogleSyncFailed, "Series moves between different Google accounts aren't supported — " \
                                "move occurrences individually or recreate the series in the target calendar."
      end
      mirror_series_move_to_google!(old_agenda, target, sched)
    end

    occurrence_date = @item.occurrence_date
    # The occurrences follow the rule — AgendaSchedule#move_items_with_series!,
    # which is where it has to live now that the familiar moves series too.
    sched.update!(agenda_id: target.id)
    # The original @item row may have been destroyed by
    # `regenerate_future!` during the preceding series update — re-resolve
    # via the schedule + date so the action's downstream `@item.serialize`
    # has a row to render (either the re-fetched row, or a fresh phantom
    # for the same occurrence date).
    @item = resolve_item_after_series_update(sched, occurrence_date)
    Agenda.broadcast_changes!([old_agenda, target])
  end

  # After a series edit that destroys/replaces materialized rows, find a
  # stand-in for the original @item: a live row that occupies the same
  # date, or a phantom built from the updated schedule.
  def resolve_item_after_series_update(sched, occurrence_date)
    sched.reload
    same_date = sched.agenda_items.where(
      start_at: sched.agenda.send(:day_range, occurrence_date),
    ).first
    return same_date if same_date

    sched.matches?(occurrence_date) ? sched.build_phantom(occurrence_date) : @item
  end

  # Move the master upstream via Google's events.move endpoint. Captures
  # the response etag so the next sync skips this row via the etag fast
  # path. Raises GoogleSyncFailed on rejection so the caller can render a
  # user-visible error.
  def mirror_series_move_to_google!(source_agenda, target_agenda, sched)
    return if sched.external_uid.blank?

    response = source_agenda.google_account.api.move_event(
      source_agenda.external_id,
      sched.external_uid,
      target_agenda.external_id,
    )
    return unless response.is_a?(::Hash)

    sched.update!(
      external_etag:       response[:etag] || sched.external_etag,
      external_updated_at: response[:updated].present? ? Time.zone.parse(response[:updated].to_s) : sched.external_updated_at,
    )
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn("[GoogleCalendar] series move failed src=#{source_agenda.id} dst=#{target_agenda.id} #{e.class}: #{e.message}")
    raise GoogleSyncFailed, ::GoogleCalendar::ItemMirror.error_message(e, "move the series")
  end

  # ---- occurrence update -----------------------------------------------

  # Applies an "only this occurrence" edit. Handles four shapes:
  #   * In-place edit on a local agenda.
  #   * In-place edit on a Google-synced agenda — also PATCHes Google.
  #   * Move within the same source kind (local↔local or Google↔Google).
  #   * Move across source kinds — duplicate locally, cancel on the other
  #     side, so Google's view doesn't keep showing a deleted occurrence
  #     and the local view picks up the row as its own.
  def apply_occurrence_update!(moved:, target:)
    if moved && cross_source_move?(@item.agenda, target)
      apply_cross_source_occurrence_move!(target: target)
      return
    end
    return move_between_google_calendars!(target) if moved && target.managed_externally?

    attrs = occurrence_update_attrs
    attrs[:agenda_id] = target.id if moved
    materialize_with(attrs)
  end

  # Google moves an event between two calendars of one account. A date of a series, or an event
  # going to another account, is made again there and taken off the first.
  def move_between_google_calendars!(target)
    in_series = @item.agenda_schedule&.external_uid.present?
    same_account = @item.agenda.google_account_id == target.google_account_id
    return remake_on_google!(target, in_series: in_series) if in_series || !same_account

    attrs = occurrence_update_attrs
    moved = @item.external_uid.present? ? ::GoogleCalendar::ItemMirror.move!(@item, target) : {}
    materialize_with(attrs.merge(agenda_id: target.id, **moved))
  end

  def remake_on_google!(target, in_series:)
    mirror = ::GoogleCalendar::ItemMirror
    # The copy would be this account's own event, with none of the answers on it.
    if @item.attendees.any? { |person| !person["self"] }
      raise GoogleSyncFailed, "This event has guests on Google, and moving it would drop them."
    end

    changes = item_params.except(:agenda_id).to_h.symbolize_keys
    shown = @item.attributes.symbolize_keys.slice(:name, :start_at, :end_at, :all_day, :location, :notes)
    local_attrs, google_attrs = ::GoogleCalendar::EventWriter.translate(
      shown.merge(changes),
      zone: @item.user.timezone,
    )
    schedule = (@item.agenda_schedule if in_series)
    date = @item.series_date
    created = mirror.insert!(target, google_attrs)
    begin
      in_series ? mirror.cancel_occurrence!(@item) : mirror.destroy!(@item)
    rescue GoogleSyncFailed
      mirror.series_delete!(target, created[:id])
      raise
    end

    ActiveRecord::Base.transaction do
      @item.materialize!({}) if @item.phantom?
      @item.update!(
        changes.except(:color).merge(local_attrs).merge(
          agenda_id:           target.id,
          agenda_schedule_id:  (@item.agenda_schedule_id unless in_series),
          detached_at:         (@item.detached_at unless in_series),
          original_start_at:   (@item.original_start_at unless in_series),
          external_uid:        created[:id],
          external_etag:       created[:etag],
          external_updated_at: Time.current,
          locally_modified_at: nil,
        ),
      )
      schedule&.add_excluded_date!(date)
    end
  end

  def apply_cross_source_occurrence_move!(target:)
    source = @item.agenda

    if source.managed_externally? && !target.managed_externally?
      cross_source_move_google_to_local!(target: target)
    elsif !source.managed_externally? && target.managed_externally?
      cross_source_move_local_to_google!(target: target)
    end
  end

  # Google → local. Cancel the specific occurrence upstream (so Google
  # stops showing it) AND add the date to the source schedule's local
  # excluded_dates (otherwise the source agenda renders a ghost phantom
  # until the next sync re-confirms the cancellation). Decouple the row
  # from the source schedule + clear external bookkeeping. For a one-off
  # we delete the event outright.
  #
  # Local mutations are wrapped in a transaction so a DB failure rolls
  # back the materialization. Google's cancellation isn't rolled back on
  # local failure — eventual consistency takes over.
  def cross_source_move_google_to_local!(target:)
    if @item.recurring?
      source_schedule = @item.agenda_schedule
      occurrence_date = @item.occurrence_date
      ::GoogleCalendar::ItemMirror.cancel_occurrence!(@item)
      ActiveRecord::Base.transaction do
        @item.materialize!({}) if @item.phantom?
        # Cut the row loose from the series BEFORE excluding the date. Writing
        # `recurrence` re-runs materialize_upcoming!, which destroys any row
        # still attached to the schedule whose date no longer matches the rule —
        # and that's exactly the row we're moving. Excluding first deleted the
        # occurrence instead of relocating it.
        @item.update!(
          agenda_id:           target.id,
          agenda_schedule_id:  nil,
          detached_at:         nil,
          original_start_at:   nil,
          external_uid:        nil,
          external_etag:       nil,
          external_updated_at: nil,
          locally_modified_at: nil,
        )
        source_schedule&.add_excluded_date!(occurrence_date)
      end
    else
      ::GoogleCalendar::ItemMirror.destroy!(@item) if @item.external_uid.present?
      @item.update!(
        agenda_id:           target.id,
        external_uid:        nil,
        external_etag:       nil,
        external_updated_at: nil,
        locally_modified_at: nil,
      )
    end
  end

  # Local → Google. Insert upstream first, then commit the local re-parent
  # + external_* fields. Transactionally so the phantom materialization
  # rolls back if Google rejects the insert.
  # Tasks and invocations can't live in Google agendas (Google only holds
  # events), so the row is coerced to :event during the move. The
  # update-action's kind guard catches the case where the user passed an
  # explicit `kind` param — this catches the silent path where they only
  # changed `agenda_id` and the existing kind was task/invocation.
  def cross_source_move_local_to_google!(target:)
    ActiveRecord::Base.transaction do
      @item.materialize!({}) if @item.phantom?
      @item.kind = :event unless @item.event?
      attrs_for_google = @item.attributes.symbolize_keys.slice(
        :name, :start_at, :end_at, :all_day, :location, :notes
      )
      # Google events require an end_at — local tasks may not have one.
      # Default to start_at + 30min so the insert always succeeds.
      attrs_for_google[:end_at] ||= (attrs_for_google[:start_at] + 30.minutes if attrs_for_google[:start_at])
      _local_attrs, google_attrs = ::GoogleCalendar::EventWriter.translate(
        attrs_for_google,
        zone: target.user.timezone,
      )
      response = ::GoogleCalendar::ItemMirror.insert!(target, google_attrs)
      @item.update!(
        agenda_id:           target.id,
        kind:                :event,
        end_at:              attrs_for_google[:end_at],
        external_uid:        response[:id],
        external_etag:       response[:etag],
        external_updated_at: ::Time.current,
        locally_modified_at: nil,
      )
    end
  end

  def cross_source_move?(source, target)
    source.managed_externally? != target.managed_externally?
  end

  # Shared with the familiar's `edit_agenda_item`, so a change made by asking lands the
  # same row as one made by dragging. See AgendaOccurrence.
  def materialize_with(attrs)
    AgendaOccurrence.apply!(@item, attrs)
  end

  def occurrence_update_attrs
    attrs = item_params.except(:agenda_id).to_h
    # First time we detach an occurrence, stamp detached_at and remember
    # the original start_at so "Restore to cycle" knows which date to put
    # the row back on. Keep agenda_schedule_id intact for the historical
    # link — items_for_range honors detached_at to avoid suppressing the
    # parent schedule's phantom on the row's current date.
    attrs.merge!(AgendaOccurrence.detach_stamps(@item))

    # Externally-synced item: the same change goes to Google first, and the
    # local attributes come back carrying Google's etag. See
    # GoogleCalendar::ItemMirror#occurrence_attrs!.
    attrs = ::GoogleCalendar::ItemMirror.occurrence_attrs!(@item, attrs) if @item.agenda.managed_externally?
    attrs
  end

  # ---- destroy helpers -------------------------------------------------

  # The series ends at this occurrence; see AgendaSchedule#cancel_from!.
  def destroy_series!
    @item.agenda_schedule.cancel_from!(@item.start_at)
  end

  # Serializes a write against an in-flight sync of the same Google agenda
  # (see GoogleCalendar::ItemMirror.with_write_lock). A lock that couldn't be
  # had in time is a 503 with a retry hint rather than an empty 500.
  def with_agenda_write_lock(*agendas, &)
    return if ::GoogleCalendar::ItemMirror.with_write_lock(*agendas, &)

    render_lock_timeout!
  end

  def render_lock_timeout!
    render json: { errors: ["Calendar is busy syncing right now — please retry in a moment."] }, status: :service_unavailable
  end

  # The app's queue sends a 502 again until it goes through, holding everything behind it.
  def render_google_sync_failed(exception)
    status = exception.temporary? ? :bad_gateway : :unprocessable_entity
    render json: { errors: [exception.message] }, status: status
  end

  def render_invite_reply_failed(exception)
    render json: { errors: [exception.message] }, status: :unprocessable_entity
  end

  # An answer to someone on the calendar who asked: it stays here, and they
  # hear it (AgendaInvitation#respond!).
  def respond_to_invitation(invitation, response_status)
    invitation.respond!(response_status)
    @item.invitations.reset
    render json: agenda_item_json(@item)
  end

  # An event somebody is waiting on an answer about. Google holds the guest
  # list for a synced one; for a mailed invite the only record of it is the
  # .ics that came with the message, and the organizer's own calendar.
  def respondable?(item)
    item.agenda.managed_externally? || item.mail_invite?
  end

  # Sends the answer wherever that event actually lives. Returns the Google
  # event id it was written against, and nil for a mailed invite — there is no
  # upstream id to keep, and `apply_rsvp_locally!` stores whatever comes back.
  def send_rsvp!(item, attendees, response_status)
    return mirror_rsvp_to_google!(item, attendees) if item.agenda.managed_externally?

    ::Emails::InviteReply.call(item: item, response: response_status)
    nil
  end

  # Which of his addresses is answering. The connected account for a synced
  # invite; for a mailed one it is the address the .ics was sent to, because
  # that is the attendee line the organizer's calendar is holding.
  def rsvp_self_address
    return @item.invite_details["replying_as"].to_s.downcase unless @item.agenda.managed_externally?

    ::GoogleCalendar::ItemMirror.assert_account!(@item.agenda)
    @item.agenda.google_account.email.to_s.downcase
  end

  # Builds the attendees array to send back to Google: existing attendees
  # with self's responseStatus replaced. If the connected account isn't
  # already in the list (e.g. invite landed before we synced) we insert it
  # so the response actually lands.
  def updated_attendees_for_self(response_status)
    account_email = rsvp_self_address
    existing = @item.attendees.map(&:to_h)
    found = false
    updated = existing.map { |a|
      if a["self"] == true || a["email"].to_s.downcase == account_email
        found = true
        a.merge("response_status" => response_status, "self" => true)
      else
        a
      end
    }
    updated << { "email" => account_email, "self" => true, "response_status" => response_status } unless found
    updated
  end

  # PATCHes Google with the new attendees list. For phantoms we resolve
  # the Google instance id first (matches the cancel-occurrence pattern).
  # Returns the Google event id we actually wrote against (caller stores
  # it on a newly-materialized row so future patches don't re-resolve).
  def mirror_rsvp_to_google!(item, attendees)
    instance_id = item.external_uid.presence
    if instance_id.blank?
      instance_id = ::GoogleCalendar::ItemMirror.instance_id(item, item.agenda_schedule) if item.agenda_schedule&.external_uid.present?
      raise GoogleSyncFailed, "Couldn't find the matching event on Google Calendar." if instance_id.blank?
    end

    body = { attendees: attendees.map { |a| google_attendee_payload(a) } }
    item.agenda.google_account.api.patch_event(
      item.agenda.external_id,
      instance_id,
      body,
    )
    instance_id
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn("[GoogleCalendar] rsvp failed agenda=#{item.agenda.id} uid=#{instance_id} #{e.class}: #{e.message}")
    raise GoogleSyncFailed, ::GoogleCalendar::ItemMirror.error_message(e, "send your response")
  end

  def google_attendee_payload(attendee)
    {
      email:          attendee["email"],
      displayName:    attendee["display_name"],
      responseStatus: attendee["response_status"],
      organizer:      attendee["organizer"],
      optional:       attendee["optional"],
      self:           attendee["self"],
    }.compact
  end

  # Persists the new self_response. Phantoms materialize as detached so the
  # response applies to this occurrence only — Google PATCHed the instance,
  # not the master, so the rest of the series stays untouched. Status
  # mirrors `event_status` for the new response: `tentative` flips status;
  # anything else (accepted/declined/needsAction) stays :confirmed and the
  # UI uses metadata.self_response for the badge / decline treatment.
  def apply_rsvp_locally!(item, instance_id, attendees, response_status)
    new_metadata = item.metadata.to_h.merge(
      "attendees"     => attendees,
      "self_response" => response_status,
    )
    new_status = response_status == "tentative" ? :tentative : :confirmed

    attrs = {
      metadata:            new_metadata,
      status:              new_status,
      locally_modified_at: Time.current,
    }
    # Phantom branch: detach into a materialized row so the per-occurrence
    # RSVP doesn't leak back into the schedule's metadata for every future
    # phantom on the same series.
    if item.phantom?
      attrs[:detached_at]       = Time.current
      attrs[:original_start_at] = item.start_at
      attrs[:external_uid]      = instance_id
      original_date = item.occurrence_date
      original_schedule = item.agenda_schedule
      item.materialize!(attrs)
      original_schedule.add_excluded_date!(original_date)
    elsif item.recurring? && !item.detached? && item.external_uid.blank?
      attrs[:detached_at]       = Time.current
      attrs[:original_start_at] = item.start_at
      attrs[:external_uid]      = instance_id
      item.update!(attrs)
    else
      attrs[:external_uid] = instance_id if item.external_uid.blank?
      item.update!(attrs)
    end
  end

  def item_params
    raw = params.require(:agenda_item).permit(
      :agenda_id, :name, :kind, :color, :local_color, :start_at, :end_at, :all_day,
      :notes, :location, :travel_nav_address, :arrive_early_minutes, :travel_by, :completed_at,
      :invocation_expression, :client_mutation_id, :status
    )
    # Cancelling goes through destroy.
    raw.delete(:status) unless raw[:status].to_s.to_sym.in?([:confirmed, :tentative])

    # Time fields cross the wire as integer epoch seconds (UTC) so the FE
    # owns timezone interpretation end-to-end. Convert here so the rest of
    # the controller + AR see proper Time values.
    [:start_at, :end_at, :completed_at].each do |key|
      raw[key] = epoch_param_to_time(raw[key]) if raw.key?(key)
    end
    raw
  end

  # Accepts: nil, "", integer, integer-string. Anything else returns nil and
  # logs (likely a stale client sending an ISO string from a pre-epoch build).
  def epoch_param_to_time(val)
    return nil if val.blank?
    return ::Time.at(val.to_i) if val.is_a?(::Numeric) || val.to_s.match?(/\A-?\d+\z/)

    ::Rails.logger.warn("[agenda_items_controller] non-epoch time param: #{val.inspect}")
    nil
  end

  def explicit_schedule_params
    params.require(:agenda_schedule).permit(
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
      :travel_nav_address,
      :arrive_early_minutes,
      :travel_by,
      :invocation_expression,
      :all_day,
      recurrence: [:freq, :interval, :unit, :by_set_pos, { by_day: [], by_month_day: [], excluded_dates: [] }],
    )
  end

  def scope
    params[:scope].to_s.to_sym.presence_in([:occurrence, :future, :series]) || :occurrence
  end

  def completion_only_update?
    # `client_mutation_id` is metadata the FE attaches to every mutation —
    # it's not a field change, so it doesn't disqualify the completion-only
    # fast path. Without this allowance, the controller falls through to
    # `apply_occurrence_update!` where `item_params` runs `epoch_param_to_time`
    # on the sentinel string `"now"` and silently writes nil to completed_at.
    keys = params.fetch(:agenda_item, {}).keys.map(&:to_s) - %w[client_mutation_id]
    keys.present? && (keys - %w[completed_at]).empty?
  end

  # Marking an event tentative, or finalizing it. Always that one date, which stays part of its
  # series, and only here: Google's copy keeps the status its organizer gave it.
  def status_only_update?
    keys = params.fetch(:agenda_item, {}).keys.map(&:to_s) - %w[client_mutation_id]
    keys == %w[status]
  end

  def completion_attrs
    raw = params[:agenda_item][:completed_at]
    val = if raw.blank? || raw.to_s == "false"
      nil
    elsif raw == "now"
      Time.current
    else
      epoch_param_to_time(raw)
    end
    attrs = { completed_at: val }
    # Persist the mutation id so a replayed PATCH (FE retry after a network
    # drop) short-circuits via the dedup check at the top of `update` instead
    # of re-running after_commit hooks + re-broadcasting.
    if (mid = client_mutation_id).present?
      attrs[:client_mutation_id] = mid
    end
    attrs
  end

  def schedule_attrs_from_item_params
    attrs = {}
    attrs[:name] = item_params[:name] if item_params[:name].present?
    attrs[:notes] = item_params[:notes] if item_params.key?(:notes)
    attrs[:location] = item_params[:location] if item_params.key?(:location)
    attrs[:travel_nav_address] = item_params[:travel_nav_address] if item_params.key?(:travel_nav_address)
    attrs[:arrive_early_minutes] = item_params[:arrive_early_minutes] if item_params.key?(:arrive_early_minutes)
    attrs[:travel_by] = item_params[:travel_by] if item_params.key?(:travel_by)
    attrs[:color] = item_params[:color] if item_params[:color].present?
    attrs[:invocation_expression] = item_params[:invocation_expression] if item_params.key?(:invocation_expression)
    attrs[:all_day] = item_params[:all_day] if item_params.key?(:all_day)
    # item_params has already coerced start_at / end_at to Time. The
    # schedule's `start_time` column is a wall-clock time-of-day, read back
    # in the calendar owner's zone whoever is editing, so it's written in it.
    if (s = item_params[:start_at])
      zone = ::ActiveSupport::TimeZone[@item.user.timezone] || ::Time.zone
      attrs[:start_time] = s.in_time_zone(zone).strftime("%H:%M")
      if (e = item_params[:end_at])
        attrs[:duration_minutes] = ((e - s) / 60).to_i
      end
    end
    attrs
  end

  # Extracts the client_mutation_id from either the request body
  # (`agenda_item.client_mutation_id`, the queue's natural payload home)
  # or a top-level `client_mutation_id` param (RSVP / completion flows
  # that don't nest under :agenda_item). Returns nil for non-PWA
  # callers so legacy paths keep working untouched.
  def client_mutation_id
    raw = params.dig(:agenda_item, :client_mutation_id) || params[:client_mutation_id]
    raw.presence
  end

  # X-Client-Mutation-At carries the wall-clock instant (epoch ms) the person made the change, so
  # one made offline and sent later still says when. If someone has changed the event since, this
  # answers 409 with the event as it stands and the app tells them theirs didn't go in.
  #
  # Skipped without the header, so callers that don't send it keep working.
  def reject_stale_client_mutation!
    raw = request.headers["X-Client-Mutation-At"]
    return if raw.blank?

    made_at = Time.zone.at(Integer(raw, 10) / 1000.0)
    # Phantoms have no row to have been changed.
    return if @item.phantom? || (@item.updated_at.to_f * 1000).round <= Integer(raw, 10)
    return unless changed_by_someone_since?(made_at)

    render json: {
      errors:  ["It was changed somewhere else"],
      current: agenda_item_json(@item),
    }, status: :conflict
  rescue ArgumentError
    # Malformed header — ignore silently rather than 500.
    nil
  end

  def already_saved(mutation_id)
    current_user.accessible_agenda_items.find_by(client_mutation_id: mutation_id)
  end

  def render_already_saved(item)
    render json: agenda_item_json(item).merge(deduped: true)
  end

  # A person's change or Google's. The app's own writes to the row (a notification going out, drive
  # times, an answer or a guest coming in) move `updated_at` too and are no reason to refuse one.
  def changed_by_someone_since?(time)
    # Nothing records what a guest account changes.
    return true if current_user.guest?
    return true if @item.external_updated_at.present? && @item.external_updated_at > time

    effects = InteractionEffect.where(target_type: "AgendaItem", target_id: @item.id.to_s)
    effects = effects.op_updated.where(created_at: time..)
    effects.pluck(:after).any? { |after| (after.to_h.keys - APP_WRITTEN).any? }
  end

  APP_WRITTEN = %w[metadata client_mutation_id].freeze
  private_constant :APP_WRITTEN
end
