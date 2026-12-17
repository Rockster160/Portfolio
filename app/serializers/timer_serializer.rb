# == Schema Information
#
# Table name: timers
#
#  id                  :bigint           not null, primary key
#  user_id             :bigint           not null
#  timer_page_id       :bigint
#  name                :text             default(""), not null
#  kind                :integer          default("countdown"), not null
#  color               :text
#  section_id          :integer
#  pos_x               :integer          default(0), not null
#  pos_y               :integer          default(0), not null
#  width               :integer          default(0), not null
#  height              :integer          default(0), not null
#  duration_ms         :bigint
#  started_at          :datetime
#  paused_at           :datetime
#  paused_remaining_ms :bigint
#  end_at              :datetime
#  repeat              :boolean          default(FALSE), not null
#  repeat_count        :integer          default(0), not null
#  require_confirm_tap :boolean          default(FALSE), not null
#  value               :integer          default(0), not null
#  step                :integer          default(1), not null
#  min_value           :integer
#  max_value           :integer
#  reset_value         :integer          default(0), not null
#  dial_config         :jsonb            not null
#  dial_step_index     :integer          default(0), not null
#  callbacks           :jsonb            not null
#  fire_jid            :string
#  fire_scheduled_for  :datetime
#  fired_at            :datetime
#  confirmed_at        :datetime
#  archived_at         :datetime
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  disabled            :boolean          default(FALSE), not null
#
class TimerSerializer
  def initialize(timer, viewer:, share: nil)
    @t = timer
    @viewer = viewer
    @share = share
  end

  def as_json
    base = {
      id:            @t.id,
      kind:          @t.kind,
      name:          @t.name,
      color:         @t.color,
      timer_page_id: @t.timer_page_id,
      section_id:    @t.section_id,
      pos_x:         @t.pos_x,
      pos_y:         @t.pos_y,
      width:         @t.width,
      height:        @t.height,
      disabled:      @t.disabled,
      updated_at:    @t.updated_at.iso8601(3),
    }

    case @t.kind.to_sym
    when :countdown
      base.merge!(
        duration_ms:         @t.duration_ms,
        started_at:          @t.started_at&.iso8601(3),
        paused_at:           @t.paused_at&.iso8601(3),
        end_at:              @t.end_at&.iso8601(3),
        paused_remaining_ms: @t.paused_remaining_ms,
        remaining_ms_now:    @t.remaining_ms,
        repeat:              @t.repeat,
        repeat_count:        @t.repeat_count,
        fired_at:            @t.fired_at&.iso8601(3),
        confirmed_at:        @t.confirmed_at&.iso8601(3),
      )
    when :counter
      base.merge!(
        value:       @t.value,
        step:        @t.step,
        min_value:   @t.min_value,
        max_value:   @t.max_value,
        reset_value: @t.reset_value,
      )
    when :dial
      base.merge!(
        dial_config:     @t.dial_config,
        dial_step_index: @t.dial_step_index,
      )
    end

    # A WAIT chip never rings (see Familiar::Timers::WAIT). The client decides that
    # off `end_at`, seconds before the server's fire arrives, so it has to be
    # here rather than something looked up when the countdown ends.
    base[:wait] = true if @t.countdown? && Familiar::Timers.wait?(@t)

    # Where it shows besides the chat. A hearth's hero drops every timer not
    # placed on it, and a household member's unless the hearth is shared. An
    # "All" hearth keeps every familiar timer, so it needs to know which are.
    if @t.countdown?
      base[:familiar]      = @t.timer_page&.slug == Familiar::Timers::PAGE_SLUG
      base[:user_id]       = @t.user_id
      base[:hearth_id]     = Familiar::Timers.hearth_id(@t)
      base[:hearth_groups] = Familiar::Timers.groups(@t)
      # A wall screen that started it acts for it when it ends (see
      # Familiar::TimersController#ended), which needs what it ends with.
      meta = @t.metadata.to_h
      base[:acting_device] = meta[Familiar::Timers::ACTING]
      base[:temperature]   = meta[Familiar::Timers::TEMPERATURE]
      base[:end_actions]   = end_actions
    end

    # A rotation can be answered before it rings, so the chip has to know what
    # its card would have offered.
    rotation = Familiar::RotationTimer.spec_for(@t) if @t.countdown?
    if rotation
      base[:rotation] = {
        again: rotation["again"].presence || Familiar::RotationTimer::DEFAULT_AGAIN,
        item:  rotation["item"],
        list:  rotation["list"],
      }
    end

    base[:callbacks] = @t.callbacks unless @share&.view_only?
    base
  end

  private

  # What happens when the countdown reaches zero, one `then` per callback.
  def end_actions
    Array(@t.callbacks).filter_map { |raw|
      cb = @t.normalize_callback(raw)
      cb[:then] if cb && cb.dig(:when, :type).to_s == "complete"
    }
  end
end
