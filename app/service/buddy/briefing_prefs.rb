module Buddy
  # What a person has asked their Today briefing to carry: which of the
  # built-in parts are in it, and a prompt of their own that goes into every
  # one.
  #
  # Kept on `User#byte_prefs` under `briefing`. Absent means the briefing as it
  # always was: every part on and no prompt.
  #
  # The prompt is the place for anything the built-in parts don't cover. It can
  # carry live data by naming a Jil task with `[jil:N]`, the marker markdown
  # pages use: each one runs as the briefing is gathered and is replaced by
  # what the task returns (#render).
  module BriefingPrefs
    module_function

    KEY = "briefing".freeze

    # Each built-in part, with what turning it off takes out of the facts
    # (Buddy::BriefingFacts.build). Labels and notes are what the settings page
    # shows and what Buddy reads back.
    PARTS = {
      checked: { label: "How you're feeling", note: "When a morning check-in comes before the briefing, your answers set its tone." },
      today:   { label: "Plans & reminders", note: "When you have events or reminders today, with when to leave for them." },
      jobs:    { label: "Chores", note: "When chores are due today." },
      weather: { label: "Weather", note: "Today's sky when it's worth a mention, and the week's forecast under the message." },
      week:    { label: "Next couple of days", note: "When something one-off is coming up tomorrow or the day after." },
      waiting: { label: "Unanswered questions", note: "When someone in the house asked you something and it's still waiting." },
      stash:   { label: "Stashed ideas", note: "Every few days, one idea you stashed and haven't come back to." },
    }.freeze

    # Long enough for several paragraphs of their own, short enough that the
    # seed stays a prompt the model reads all of.
    PROMPT_MAX = 2000

    JIL_EMBED = /\[jil:\s*(\d+)(?:\?([^\]\s]*))?\]/

    def prefs(user)
      user&.byte_prefs.to_h[KEY].to_h
    end

    def prompt(user)
      prefs(user)["prompt"].to_s
    end

    def off(user)
      Array(prefs(user)["off"]).map(&:to_sym) & PARTS.keys
    end

    def on?(user, part)
      off(user).exclude?(part.to_sym)
    end

    # `prompt` replaces the whole prompt when given (blank clears it). `parts`
    # is a part => on/off hash, and only the parts named in it change.
    def save!(user, prompt: nil, parts: nil)
      current = prefs(user)
      saved   = current.dup
      unless prompt.nil?
        text = prompt.to_s.strip
        raise ArgumentError, "Keep it under #{PROMPT_MAX} characters" if text.length > PROMPT_MAX

        saved["prompt"] = text
      end
      unless parts.nil?
        off = off(user)
        parts.to_h.each { |part, on|
          key = part.to_s.to_sym
          raise ArgumentError, "There's no #{part} part" unless PARTS.key?(key)

          ActiveModel::Type::Boolean.new.cast(on) ? off.delete(key) : (off |= [key])
        }
        saved["off"] = off.map(&:to_s)
      end
      saved = saved.compact_blank
      user.update!(byte_prefs: user.byte_prefs.to_h.merge(KEY => saved)) if saved != current
      saved
    end

    # The prompt with every `[jil:N]` run and replaced, and whatever the tasks
    # asked to have shown under the message.
    #
    # A task returning a String is text in the prompt. A Hash gives `prompt`
    # for the prompt and `show` for markdown put under the reply exactly as
    # written - a chart, a table - the way the forecast table goes on. A task
    # returning nothing takes its marker away, which is how a nudge that only
    # comes some mornings says "not today".
    #
    # Only the person's own tasks run. A marker naming anything else, or a task
    # that fails, leaves nothing behind: one broken task costs its own line and
    # never the briefing.
    def render(user)
      text = prompt(user)
      return { prompt: "", show: [] } if user.nil? || text.blank?

      show = []
      out = text.gsub(JIL_EMBED) {
        id, query = Regexp.last_match(1), Regexp.last_match(2)
        result = run(user, id, query)
        show << result[:show] if result[:show].present?
        result[:prompt]
      }
      { prompt: tidy(out), show: show }
    end

    def run(user, id, query)
      task = user.accessible_tasks.find_by(id: id)
      return {} if task.nil?

      params = Rack::Utils.parse_nested_query(query.to_s)
      raw    = task.execute({ briefing: true, params: params }, auth: :buddy, auth_id: user.id, trigger_scope: :briefing)
      result = raw.ctx[:return_val]
      return { prompt: text_of(result) } unless result.is_a?(::Hash)

      result = result.with_indifferent_access
      { prompt: text_of(result[:prompt] || result[:content]), show: text_of(result[:show]) }
    rescue StandardError => e
      Rails.logger.warn("[Buddy::BriefingPrefs] task #{id} failed: #{e.class}: #{e.message}")
      {}
    end

    def text_of(value)
      case value
      when nil, false then ""
      when ::Array then value.map { |v| text_of(v) }.compact_blank.join("\n")
      else value.to_s.strip
      end
    end

    # A marker that came back empty leaves its line blank, and a run of blank
    # lines reads as a gap where something was meant to be.
    def tidy(text)
      text.gsub(/[ \t]+$/, "").gsub(/\n{3,}/, "\n\n").strip
    end

    # The prompt a paragraph at a time, which is how Buddy adds to it and takes
    # from it (the edit_briefing tool).
    def paragraphs(user)
      prompt(user).split(/\n\s*\n/).map(&:strip).compact_blank
    end

    # The one paragraph holding these words.
    def paragraph!(user, words)
      want  = words.to_s.downcase.squish
      found = paragraphs(user).select { |para| para.downcase.squish.include?(want) }
      raise "nothing in their briefing prompt says #{words.inspect}" if found.empty?
      raise "more than one paragraph says #{words.inspect}; say more of it" if found.many?

      found.first
    end

    # "Weather, chores" as part => on, by label or key.
    def parts_from(names, on)
      names.to_s.split(",").map(&:strip).compact_blank.to_h { |name|
        key = PARTS.find { |k, part| [k.to_s, part[:label].downcase].include?(name.downcase) }&.first
        raise "there's no #{name} part; they are #{PARTS.values.pluck(:label).join(", ")}" if key.nil?

        [key, on]
      }
    end
  end
end
