module Familiar
  # Familiar hero timer chips: hydrate the live list, and pause / resume / cancel /
  # acknowledge from a tap or swipe. Delegates the actual lifecycle to the Timer
  # model (server-authoritative), then broadcasts so every open surface stays in
  # sync. Scoped to the person's OWN Familiar timers - never another page's.
  class TimersController < ApplicationController
    before_action :authorize_user
    before_action :authorize_owner

    # Initial hydrate for the hero on page load / reconnect. A hearth asks with
    # its id and gets only the timers placed on it.
    def index
      hearth = Conversation.accessible_hearths_for(current_user).find_by(id: params[:hearth_id]) if params[:hearth_id]
      timers = hearth ? Familiar::Timers.live_for_hearth(hearth) : Familiar::Timers.live_for(current_user)
      render json: {
        page_id: Familiar::Timers.page_for(current_user).id,
        timers:  timers.map { |t| TimerSerializer.new(t, viewer: current_user).as_json },
      }
    end

    # A tap on a kitchen timer button: the countdown starts at once, named for
    # what it is timing.
    #
    # A wall screen queues its taps and may send one late, or twice when the
    # answer was lost, so it says when it was pressed (`started_at`) and gives
    # the tap an id (`client_id`): a repeat answers the timer the first made.
    # `for_user_id` starts it for a household member, `hearth_id` puts it on the
    # Hearth it was started from, and `device` is the screen that acts for it
    # when it ends.
    def create
      seconds = params[:seconds].to_i
      return head(:unprocessable_entity) unless seconds.between?(1, Familiar::Timers::MAX_SECONDS)

      for_user = User.find_by(id: params[:for_user_id]) if params[:for_user_id].present?
      return head(:forbidden) if params[:for_user_id].present? && for_user.nil?

      started = Familiar::Timers.start_from_screen!(
        current_user,
        seconds:     seconds,
        label:       params[:name],
        for_user:    for_user,
        started_at:  HearthSync.pressed_at(params, legacy: params[:started_at]),
        client_id:   params[:client_id],
        hearth_id:   params[:hearth_id],
        device:      params[:device],
        temperature: params[:temperature],
      )
      return head(:forbidden) if started.nil?

      render json: serialize(started), status: :created
    end

    def pause
      timer.pause!(at: tapped_at) if first_tap?
      timer.broadcast(reason: :paused)
      render json: serialize(timer)
    end

    def resume
      timer.resume!(at: tapped_at) if first_tap?
      timer.broadcast(reason: :resumed)
      render json: serialize(timer)
    end

    # A new time left, from the kitchen timers' adjust popover. The length stays
    # what it was started at.
    def remaining
      seconds = params[:seconds].to_i
      return head(:unprocessable_entity) unless seconds.between?(1, Familiar::Timers::MAX_SECONDS)

      timer.change_remaining!(seconds * 1000, at: tapped_at) if first_tap?
      timer.broadcast(reason: :adjusted)
      render json: serialize(timer)
    end

    # The screen that started a timer saw it end while it couldn't reach the
    # server, and did its own part: the sound, Home Assistant, a chained timer
    # shown on the spot. What only the server can do - a push, a spell, the
    # chain itself - runs here, once: the timer's own fire claims the same end
    # (Timer#end_key), so whichever arrives second does nothing. An end the
    # timer has since moved past (paused, restarted, cancelled) is not this one.
    def ended
      ended_at = Time.zone.parse(params[:end_at].to_s) if params[:end_at].present?
      current = timer.end_at && ended_at && timer.end_at.to_i == ended_at.to_i
      ran = current && timer.fired_at.nil? && timer.fire_and_maybe_repeat!(at: ended_at)
      Familiar::Timers.on_fired(timer) if ran
      render json: serialize(timer).merge(ran: !!ran)
    end

    # The person acknowledged an alarm (tapped the fired chip / the page). Clears
    # the fired state so the chip drops out of the alarming treatment.
    def confirm
      timer.confirm!
      render json: serialize(timer)
    end

    # Swipe-away = archive. Cancels the pending fire + mid-countdown jobs, then
    # broadcasts a removal so the chip disappears everywhere.
    #
    # A rotation's card is left standing. Tapping a ringing chip is how the
    # noise gets stopped, and taking the question away with it answered "did
    # you rotate it" with Skip three seconds after it was asked.
    def destroy
      Familiar::Timers.stop!(timer, keep_question: true) if timer.archived_at.nil?
      head :no_content
    end

    # A rotation answered from its countdown, before it rings: Again, Done or
    # Skip, the same three its card offers. 422 for anything else.
    def answer
      choice = Familiar::RotationTimer.answer_early!(timer, params[:choice])
      return head(:unprocessable_entity) if choice.nil?

      render json: { choice: choice }
    end

    private

    def authorize_owner
      head :forbidden unless current_user&.familiar_access?
    end

    # Only Familiar's timers are reachable here - a regular timer id 404s. A
    # household member's is reachable once it's placed on a hearth, so the
    # screen showing it can pause, cancel or acknowledge it.
    def timer
      @timer ||= Familiar::Timers.reachable(current_user, params[:id]) || raise(ActiveRecord::RecordNotFound)
    end

    # When a queued tap happened (see HearthSync.pressed_at), or now.
    def tapped_at
      HearthSync.pressed_at(params, legacy: params[:at]) || Time.current
    end

    # A queued tap sent twice, its answer lost the first time, changes nothing
    # the second.
    def first_tap?
      tap_id = params[:client_mutation_id].presence
      return true if tap_id.nil?

      OnceKey.claim("timer-tap:#{tap_id}")
    end

    def serialize(timer)
      TimerSerializer.new(timer, viewer: current_user).as_json
    end
  end
end
