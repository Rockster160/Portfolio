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
    def create
      seconds = params[:seconds].to_i
      return head(:unprocessable_entity) unless seconds.between?(1, Familiar::Timers::MAX_SECONDS)

      started = Familiar::Timers.create!(user: current_user, seconds: seconds, label: params[:name])
      render json: serialize(started), status: :created
    end

    def pause
      timer.pause!
      timer.broadcast(reason: :paused)
      render json: serialize(timer)
    end

    def resume
      timer.resume!
      timer.broadcast(reason: :resumed)
      render json: serialize(timer)
    end

    # A new time left, from the kitchen timers' adjust popover. The length stays
    # what it was started at.
    def remaining
      seconds = params[:seconds].to_i
      return head(:unprocessable_entity) unless seconds.between?(1, Familiar::Timers::MAX_SECONDS)

      timer.change_remaining!(seconds * 1000)
      timer.broadcast(reason: :adjusted)
      render json: serialize(timer)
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
      Familiar::Timers.stop!(timer, keep_question: true)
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

    def serialize(timer)
      TimerSerializer.new(timer, viewer: current_user).as_json
    end
  end
end
