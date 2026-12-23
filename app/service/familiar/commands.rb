module Familiar
  # Keys a spell leaves for Familiar to fill, and running whatever fills them.
  #
  # A spell declares one by calling `Familiar.command("Bathroom Button")`, and
  # the items saved for it live in the owner's crystal under `familiar_commands`,
  # where the Arcana crystals page can show and edit them. Each item is a talent
  # call in the ritual shape, `{ talent_name:, payload: }`, and `ask_familiar` is the
  # one item that isn't a talent: its `text` goes back to Familiar as a fresh request.
  module Commands
    module_function

    CRYSTAL_KEY = :familiar_commands
    ASK = "ask_familiar".freeze
    # What an item may carry beside its call: the condition that has to hold
    # at the press for it to run.
    ONLY_IF = "only_if".freeze
    GATE_KEYS = [ONLY_IF, "only_if_any"].freeze

    # A literal key: `Familiar.command("Top Button")`. A key built at run time
    # can't be found by reading the code, so it can't be offered either.
    KEY_RX = /Familiar\.command\(\s*"([^"]+)"/

    # A press's state in the `hass` cache: "single", or "hold-3" for the third
    # button on a remote. Every press is recorded there by its device's name.
    PRESS_RX = /\A(?:single|double|hold)(?:-\d+)?\z/
    PRESSES = %i[single double hold].freeze

    # Each spell that calls a key, as [key, attunement], keys as the code spells
    # them.
    def slots(user)
      spells = user.spells.active.enabled.where("code LIKE ?", "%Familiar.command(%")
      spells.pluck(:code, :attunement).flat_map { |code, attunement|
        code.to_s.scan(KEY_RX).flatten.map { |key| [key.strip, attunement.to_s] }
      }.uniq { |key, _| key.downcase }.sort_by { |key, _| key.downcase }
    end

    # The keys this person's spells call, as the code spells them.
    def keys(user)
      slots(user).map(&:first)
    end

    # The key a spell on this attunement already calls, so a second "program
    # button 9" fills the first one's key instead of making another spell.
    def key_on(user, attunement)
      slots(user).find { |_, on| on == attunement }&.first
    end

    # Every button that has reported a press, by the name the house gives it.
    # A spell can record its own press under its key, and those aren't devices,
    # unless a key's attunement is bound to that name: a button programmed under
    # its own name ("Btn#6") is still that button.
    def buttons(user)
      taken = slots(user).filter_map { |key, attunement|
        key.downcase unless attunement[/device_name::"([^"]+)"/, 1]&.casecmp?(key)
      }
      presses = user.crystals.get(:hass).to_h.select { |_, entry|
        entry.is_a?(Hash) && entry.with_indifferent_access[:state].to_s.match?(PRESS_RX)
      }
      presses.keys.map(&:to_s).reject { |name| taken.include?(name.downcase) }.sort_by(&:downcase)
    end

    # The button they meant: "button 9" is "Btn#9", in any case or order.
    def button(user, said)
      wanted = words(said)
      buttons(user).find { |name| words(name) == wanted }
    end

    def words(text)
      text.to_s.downcase.scan(/[a-z0-9]+/).map { |word| word == "btn" ? "button" : word }.sort
    end

    # The Arcana attunement for what should run a new key: a button's press, words
    # said to Incantation, or an attunement written out. Nil when none was given.
    def attunement_for(user, button: nil, press: nil, phrase: nil, attunement: nil)
      return button_attunement(user, button, press) if button.present?
      return phrase_attunement(phrase) if phrase.present?
      return if attunement.blank?

      attunement = attunement.to_s.squish
      if Arcana::AttunementMatch.scope_of(attunement).blank? || attunement.match?(/\Asigil\(/i)
        raise "#{attunement.inspect} isn't an attunement"
      end

      attunement
    end

    def button_attunement(user, said, press)
      name = button(user, said)
      if name.nil?
        known = buttons(user)
        heard = known.any? ? "the ones that have are #{known.to_sentence}" : "none have yet"
        raise "no button called #{said.to_s.inspect} has been pressed - #{heard}. A new " \
              "button shows up here once it's pressed"
      end
      if press.present? && PRESSES.exclude?(press.to_s.downcase.to_sym)
        raise "press has to be single, double or hold"
      end

      type = " type::#{press.to_s.downcase}" if press.present?
      %(hass-button:device_name::"#{name}"#{type})
    end

    def phrase_attunement(phrase)
      words = phrase.to_s.downcase.scan(/[a-z0-9']+/)
      raise "a phrase needs words in it" if words.empty?

      "incant:/^#{words.join("\\s+")}[.!?]?$/"
    end

    # Makes the spell that runs `key` whenever `attunement` fires. It's an
    # ordinary spell, so it can be found and changed on the Arcana page.
    def create!(user, key, attunement)
      return if key_on(user, attunement)

      user.spells.create!(
        name:       key,
        attunement: attunement,
        enabled:    true,
        code:       made_code(key),
      )
    end

    def made_code(key)
      %(ran = Familiar.command("#{key}")::Boolean)
    end

    # The spell `create!` made for a key, still exactly as it made it. One that
    # was written by hand, or edited since, does more than run the key, so
    # clearing the key leaves it alone.
    def made_spell(user, key)
      user.spells.active.find_by(name: key, code: made_code(key))
    end

    # How a key gets run, for the roster: "pressing Btn#4".
    def invocation_phrase(attunement)
      if (device = attunement[/\Ahass-button:device_name::"([^"]+)"/, 1])
        press = attunement[/type::(\w+)/, 1]
        return [press, "pressing #{device}"].compact.join(" ")
      end
      words = attunement[%r{\Aincant:/\^(.+?)\[\.!\?\]\?\$/\z}, 1]
      %(saying "#{words.gsub("\\s+", " ")}") if words
    end

    # The key they meant: in any case, or the same words in any order. Failing
    # that, the key a button runs by the button's own name, so "btn 4" finds
    # the key called "Button" that pressing Btn#4 runs.
    def key(user, said)
      wanted = words(said)
      found = slots(user)
      named = found.find { |key, _| words(key) == wanted }
      named ||= found.find { |_, attunement|
        device = attunement[/device_name::"([^"]+)"/, 1]
        device && words(device) == wanted
      }
      named&.first
    end

    # Each key with what runs it, for telling them which keys there are:
    # "Button (pressing Btn#4)".
    def described_keys(user)
      slots(user).map { |key, attunement|
        trigger = invocation_phrase(attunement)
        trigger ? "#{key} (#{trigger})" : key
      }
    end

    def items(user, key)
      Array(user.crystals.dig(CRYSTAL_KEY, key)).map { |item| item.to_h.deep_stringify_keys }
    end

    def save!(user, key, list)
      user.crystals.dig_set(CRYSTAL_KEY, key, list.presence)
    end

    # Words about holding a button, and the ones that say the tap should stop
    # doing what it does.
    # Words that set what a button does from now on rather than asking for
    # something now: "btn 7 should flash ...", "program button 7 to ...",
    # "when I hold button 7, ...".
    PROGRAMMING_RX = /
      \b(?:program|set|make)\s+(?:the\s+|my\s+)?(?:btn|button)\b |
      \b(?:btn|button)\s*\#?\s*\d+\s+(?:should|will|is\s+to|to)\b |
      \bwhen\s+(?:I\s+)?(?:press|hold|tap|click)\b
    /ix

    # A spell run now, in a turn that is programming a button, is a test
    # nobody asked for: the light flashes or the door moves before the button
    # is even saved. The button runs it when pressed.
    def check_not_programming!(said)
      return unless said.to_s.match?(PROGRAMMING_RX)

      raise "they're setting what a button does from now on, so nothing runs now - save it to " \
            "the button with set_command, and they press it to try it"
    end

    HOLD_RX = /\b(?:hold|holds|holding|held|long[- ]?press)/i
    DROP_TAP_RX = /\b(?:instead|any ?more|no longer|stop)\b/i

    # Asked to make a hold do something, a save that loses what the key does
    # now: the new call ungated, so every press runs it, or a call the key has
    # left out. Asked with no word about holding, a replace goes through as
    # given.
    def check_hold!(user, key, list, said:)
      return unless said.to_s.match?(HOLD_RX)
      return if said.to_s.match?(DROP_TAP_RX)

      before = items(user, key)
      return if before.empty?

      list = list.map { |item| item.to_h.deep_stringify_keys }
      kept = list.map { |item| item["talent_name"].to_s }
      dropped = before.reject { |item| kept.include?(item["talent_name"].to_s) }
      return if dropped.empty? && list.any? { |item| press?(item[ONLY_IF]) }

      now = before.map { |item| phrase(item) }.to_sentence
      lost = dropped.any? ? "drop that" : "run the new call on every press"
      raise "#{key} now does #{now} on any press, and this save would #{lost}. " \
            "To keep the tap and add a hold, save both: what it does now, with every argument " \
            "shown after the summary, gated {\"press\": \"single\"}, and the new call gated " \
            "{\"press\": \"hold\"}"
    end

    def press?(condition)
      case condition
      when Hash then condition["kind"].to_s == "press" || press?(condition["of"])
      when Array then condition.any? { |part| press?(part) }
      else false
      end
    end

    # The condition an item was saved with, from the rows `set_command` takes
    # beside its call (`only_if`, and `only_if_any` for any one of them).
    # Checked against the house as it is now, so a device or sigil that
    # doesn't exist is refused while they're still in the conversation.
    def gate(user, row)
      rows = row[ONLY_IF]
      return nil if rows.blank?

      rows = [rows] unless rows.is_a?(Array) || rows.is_a?(String)
      match = ActiveModel::Type::Boolean.new.cast(row["only_if_any"]) ? :any : :all
      condition = ScheduleCondition.from_rows(rows, match: match)
      ScheduleCondition.validate!(condition, user, presses: true)
      condition&.deep_stringify_keys
    end

    # The step's own phrase, then every argument it carries. The phrase names
    # one argument at most, and a key is changed by saving it whole again, so a
    # save rebuilt from the phrase alone loses whatever it left out.
    def phrase(item)
      [step_phrase(item), ScheduleCondition.describe(item[ONLY_IF])].compact.join(" ")
    end

    def step_phrase(item)
      return "ask Familiar: \"#{item.dig("payload", "text")}\"" if item["talent_name"] == ASK

      args = (item["payload"] || {}).to_h
      named = Ritual::PHRASE_ARGS.find { |arg| args[arg].present? }
      rest = args.except(named, Familiar::Talents::COUNT_ARG.to_s).filter_map { |arg, value|
        "#{arg}: #{value.is_a?(String) ? value : value.to_json}" unless value.nil? || value == ""
      }
      [Ritual.step_phrase(item), ("(#{rest.join(", ")})" if rest.any?)].compact.join(" ")
    end

    # Each key and what it does now, after the talent's summary, then each button
    # with nothing on it.
    def roster(user)
      taken = slots(user)
      rows = taken.map { |key, attunement|
        list = items(user, key)
        does = list.any? ? list.map { |item| phrase(item) }.join(", ") : "nothing yet"
        "#{key} (#{[invocation_phrase(attunement), does].compact.join(": ")})"
      }
      bound = taken.filter_map { |_, attunement| attunement[/device_name::"([^"]+)"/, 1]&.downcase }
      free = buttons(user).reject { |name| bound.include?(name.downcase) }
      rows + free.map { |name| "button #{name} (nothing on it yet)" }
    end

    # What Familiar is told when an `ask_familiar` item runs.
    ASK_SEED = "%<key>s just ran, and they set it to mean this: \"%<text>s\". Do that now, exactly " \
               "as if they had just asked you, and say briefly what you did.".freeze

    # False when nothing is saved under the key, or when the key is already
    # running further up: a step that casts the spell holding it would
    # otherwise press it again from inside its own press.
    #
    # Every item's condition is asked before any item runs, so "add it if it's
    # missing, take it off if it's there" can't see its own first half.
    #
    # `press` is the button press that started the run ("single", "hold"), so
    # an item can be kept to one kind of press.
    def run!(user, key, press: nil)
      list = items(user, key)
      running = (Thread.current[:familiar_commands_running] ||= [])
      return false if list.empty? || running.include?(key)

      running << key
      mine = true
      conversation = Familiar::CompanionRelay.conversation_for(user)
      list = list.select { |item| holds?(user, conversation, key, item, press) }
      asks, steps = list.partition { |item| item["talent_name"] == ASK }
      if steps.any?
        rows = steps.map { |item| item.slice("talent_name", "payload") }
        markers = Ritual.new(steps: rows).markers
        Familiar::ProposalBuilder.run_markers!(
          user: user, conversation: conversation, markers: markers, body: nil, quiet: true,
        )
      end
      asks.each { |item|
        Familiar::CompanionDelivery.deliver_prompt(
          user:         user,
          conversation: conversation,
          seed:         format(ASK_SEED, key: key, text: item.dig("payload", "text")),
          metadata:     { kind: :familiar_invocation, hidden: true, source: :arcana_command },
        )
      }
      true
    ensure
      running.delete(key) if mine
    end

    # A condition that doesn't hold skips its item without a word: that's the
    # press doing what it was set to. One that can't be answered skips it too,
    # and says so, because that press needs a look.
    def holds?(user, conversation, key, item, press=nil)
      return true if item[ONLY_IF].blank?

      ScheduleCondition.met?(item[ONLY_IF], user: user, press: press)
    rescue StandardError => e
      Familiar::ActivityChip.post!(
        conversation: conversation,
        user:         user,
        talent_name:  :set_command,
        body:         "#{key} skipped #{step_phrase(item)}",
        ok:           false,
        detail:       "couldn't check #{ScheduleCondition.describe(item[ONLY_IF])}: #{e.message}",
      )
      false
    end
  end
end
