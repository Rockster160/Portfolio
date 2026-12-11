module Familiar
  # A morning briefing that waits for the person to check in first.
  #
  # When the Today reminder comes due it invokes `briefing:due` in Arcana
  # before anything is written, so a spell can ask whatever it asks first. A
  # summons created with `holds_briefing` in its data then holds the briefing
  # back: it goes out the moment the last of those summons made today is
  # answered or skipped, and their answers go into it (see #answers), so how
  # they said they're doing is what sets how it's written.
  #
  # With nothing attuned, or nothing that holds it, the briefing goes out on
  # time exactly as before.
  module BriefingHold
    module_function

    KEY   = "holds_briefing".freeze
    SCOPE = :briefing

    # Stamped on the Today reminder while a briefing is waiting, so the wait
    # survives a deploy and is gone once the day it was for is over.
    HELD = "held".freeze

    # Called as the scheduled briefing comes due. Returns the Today reminder
    # it's now waiting on, or nil when it can go out now.
    def hold!(user, conversation)
      ::Arcana.invoke(user, SCOPE, { action: :due })
      return nil unless holding(user).exists?

      reminder = Familiar::TodaySchedule.for(user)
      return nil if reminder.nil?

      held = { "conversation_id" => conversation.id, "at" => Time.current.iso8601 }
      reminder.update!(metadata: reminder.metadata.to_h.merge(HELD => held))
      reminder
    end

    # Sends the waiting briefing once nothing holds it any longer. Rides the
    # invocation AFTER the spells attuned to it have run, so the follow-ups a
    # spell creates in answer to a check-in are already holding it by now.
    def dispatch(user, scope, payload)
      return unless scope.to_s == "summons"
      return unless Familiar::SummonsDelivery::ENDINGS.key?(Familiar::SummonsDelivery.arcana_attr(payload, :status).to_s)

      release!(user)
    end

    def release!(user)
      return if user.nil?

      reminder = Familiar::TodaySchedule.for(user)
      return if reminder.nil?

      conversation = nil
      reminder.with_lock {
        held = reminder.metadata.to_h[HELD]
        next if held.blank? || holding(user).exists?

        reminder.update!(metadata: reminder.metadata.except(HELD))
        next unless today?(user, held["at"])

        # A wait can last all day, long enough for the thread it was held in to
        # stop being theirs.
        Familiar::TodaySchedule.follow_primary!(reminder)
        conversation = reminder.conversation
      }
      Familiar::TodayBriefing.post!(user, conversation, source: :today_scheduled) if conversation
    rescue StandardError => e
      Familiar::Errors.report(section: "briefing_hold.release", exception: e, user: user)
      nil
    end

    # Summons that hold today's briefing and are still waiting for an answer.
    # Only today's: one left unanswered yesterday is no reason to go quiet.
    def holding(user)
      flagged(user).unanswered.where(created_at: day_start(user)..)
    end

    # What they answered before this morning's briefing, as
    # `{ title:, lines: }`, one per summons. Only what they actually gave goes
    # in - a slider they never touched is not in the response at all.
    def answers(user)
      scope = flagged(user).where.not(response: nil).where(created_at: day_start(user)..)
      scope.order(:id).filter_map { |summons|
        lines = answer_lines(summons)
        { title: summons.question.to_s, lines: lines } if lines.any?
      }
    end

    def answer_lines(summons)
      response = summons.response.is_a?(Hash) ? summons.response : {}
      options  = Array(summons.options).select { |o| o.is_a?(Hash) }.map(&:deep_symbolize_keys)
      options.filter_map { |option|
        next if option[:type].to_s.in?(%w[hidden hint])

        question = option[:question].to_s
        value    = Array.wrap(response[question]).map(&:to_s).compact_blank.join(", ")
        next if value.blank? || value == "false"

        value = scale_value(value, option) if option[:type].to_s == "scale"
        "#{question}: #{value}"
      }
    end

    # Where the slider starts is what a figure is read against. A slider that
    # starts in the middle measures both ways from there, so its middle is
    # level, not halfway down the scale.
    def scale_value(value, option)
      read = "#{value} of #{option[:max] || 100}"
      start = option[:default]
      start.nil? || start.to_s.strip.empty? ? read : "#{read} (the slider starts at #{start})"
    end

    def flagged(user)
      user.summonses.where("summonses.params ->> ? = 'true'", KEY)
    end

    def day_start(user)
      Familiar::Day.range(user).first
    end

    def today?(user, at)
      time = Time.zone.parse(at.to_s)
      time.present? && time >= day_start(user)
    end
  end
end
