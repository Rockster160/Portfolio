module Familiar
  # The chore settings edit_chore carries beyond its plain columns: a bump held
  # until the chore is next done, an escalation, and a skip-if-done-recently.
  # Each is read off the talent's arguments and checked in `confirm`, so a bad
  # value comes back while the model can still say so, then turned into the
  # columns it writes in `execute`.
  #
  # Resolved shapes, all of them nil when the argument wasn't given:
  #   bump:       a level, or "clear" to take the bump off
  #   escalation: { "after_days" => n, "to" => level }, after_days 0 to take it off
  #   skip_days:  a day count, 0 to take the rule off
  module ChoreRules
    module_function

    def days(value, arg)
      text = value.to_s.strip
      return nil if text.empty?

      days = Integer(text, exception: false)
      raise "#{arg} has to be a whole number of days, 0 to take it off" if days.nil? || days.negative?

      days
    end

    # Half a rule is filled in from what the chore already has, so "make it
    # critical instead" changes the level and keeps the wait.
    def escalation(payload, chore)
      after = days(payload[:escalate_after_days], :escalate_after_days)
      named = payload[:escalate_to].to_s.strip.presence
      return nil if after.nil? && named.nil?
      return { "after_days" => 0 } if after&.zero?

      level = named && Chore.priority_key(named)
      if named && (level.nil? || level == "none")
        raise "unknown escalate_to #{named.inspect} — use critical, high, normal, or low"
      end

      after ||= chore.escalate_after_days
      level ||= chore.escalate_to
      raise "escalating needs both escalate_after_days and escalate_to" if after.nil? || level.nil?

      { "after_days" => after, "to" => level }
    end

    def attrs(payload)
      out = {}
      bump = payload[:bump]
      if bump == "clear"
        out.merge!(priority_bump: nil, priority_bumped_at: nil)
      elsif bump.present?
        out.merge!(priority_bump: bump, priority_bumped_at: Time.current)
      end

      rule = payload[:escalation].presence&.to_h&.stringify_keys
      if rule
        after = rule["after_days"].to_i
        out[:escalate_after_days] = (after if after.positive?)
        out[:escalate_to]         = (rule["to"] if after.positive?)
      end

      unless payload[:skip_days].nil?
        days = payload[:skip_days].to_i
        out[:skip_if_done_within_days] = (days if days.positive?)
      end
      out
    end

    def label_lines(payload)
      lines = []
      bump = payload[:bump]
      lines << (bump == "clear" ? "no bump" : "bumped to #{bump} until done") if bump.present?

      rule = payload[:escalation].presence&.to_h&.stringify_keys
      if rule
        after = rule["after_days"].to_i
        lines << (after.positive? ? "#{rule["to"]} after #{after} days waiting" : "no escalation")
      end

      unless payload[:skip_days].nil?
        days = payload[:skip_days].to_i
        lines << (days.positive? ? "skip a day if done #{days} #{"day".pluralize(days)} before" : "no skip rule")
      end
      lines
    end
  end
end
