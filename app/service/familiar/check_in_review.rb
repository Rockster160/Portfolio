module Familiar
  # One last look at a check-in before it goes out.
  #
  # A check-in is placed days ahead, and a lot can happen to the thing it is
  # about in that time without anyone saying so to Familiar: the interview got
  # cancelled, the application turned into a rejection that came in by mail,
  # the trip moved, or the row was written about something too small to ask
  # about at all. The background pass (Familiar::Compile) only ever acts on a
  # follow-up a conversation touched, so nothing else would notice.
  #
  # So the same model, with the same hands (Compile::Toolbox), reads the row,
  # its thread and what has been said since, and keeps it relevant: closes it,
  # moves it, rewrites it, or leaves it to be asked. Only a row still due
  # afterwards goes out, in whatever words it was left with.
  #
  # The same look runs when a chore or event a row was watching for happens
  # (Familiar::LoreWatch, `revisit!`), which is usually the thing being done.
  module CheckInReview
    module_function

    # What it may do: look, then retire, move, rewrite or watch. Never write a
    # new row: that belongs to a conversation, and this one has none.
    TOOLS = %w[search_lore read_conversation revise_lore close_lore set_check_in watch_for].freeze

    # A single row to judge, so a few rounds is plenty: a look or two, then an
    # answer.
    MAX_ROUNDS = 6

    # What it is shown of what was said since: enough to see whether the thing
    # already came up, and `read_conversation` reaches further when it didn't.
    RECENT = 40

    # Who a follow-up is for, said once and shared by both looks and by the
    # background pass that writes them.
    FRIEND_TEST = <<~TXT.strip.freeze
      A follow-up is something a friend you talk to would actually come back to: how the interview went, whether the vet visit sorted the limp, how the trip was, whether Fae's nails finally got trimmed after they were catching on the carpet. Not a nag ("did you take the bins out yet?" is a reminder, not a friend), not a fact that needs no asking about, and nothing so small that being asked about it would feel like being managed.
    TXT

    INSTRUCTIONS = <<~TXT.freeze
      Familiar is about to check in with the person you're reading about: ask them, unprompted, about the row below. You are the last look before it does, and your job is to keep check-ins relevant and natural. A friend who remembered would ask about it now; a stale, trivial or already-answered question is worse than none.

      #{FRIEND_TEST}

      Decide where it stands TODAY, from the row, its thread and what has been said since, and act with the tools:

      - It happened, it's over, or they already told Familiar how it went: `close_lore` with "done".
      - It stopped being worth asking about: no longer true, superseded by another row, too small to interrupt anyone for, or never a question for them in the first place: `close_lore` with "dropped".
      - The question stands, but not now (the thing moved, it hasn't happened yet, or it would land better in a few days): `set_check_in` with the days, or `relevant_days` when it is waiting on a date.
      - The question stands but the row reads wrong today (a relative date, a detail that has since changed): `revise_lore`, and it is asked in the new words.
      - It's a good question to ask now: call nothing and say "ask".

      Every `note` says why, in one sentence. `search_lore` finds other rows about the same thing, and `read_conversation` reads further back than you're shown. Nothing you do here is seen by the person.
    TXT

    REVISIT = <<~TXT.freeze
      Something the row below was waiting on just happened - it's at the top of what you're given. Take another look at the row in the light of it, and act with the tools:

      - Usually it means the thing is done: `close_lore` with "done", and a `note` saying what happened.
      - If it only settled part of it, `revise_lore` so the row says what is still open.
      - If what's left is better asked about later, `set_check_in`.
      - If it changes nothing, call nothing.

      #{FRIEND_TEST} A row that fails that test is `close_lore` with "dropped" whatever just happened. Nothing you do here is seen by the person.
    TXT

    # Another look because what the row was watching for happened. Silent:
    # whatever it decides lands on the row, and a check-in it moved gets a job.
    def revisit!(lore, happened:, now: Time.current)
      conversation = Familiar::CompanionRelay.conversation_for(lore.user)
      return if conversation.nil?

      due      = lore.check_in_at
      messages = recent(conversation, lore)
      box      = Familiar::Compile::Toolbox.new(
        user: lore.user, conversation: conversation, messages: messages, now: now,
      )
      zone  = Familiar::Day.zone(lore.user)
      intro = "Just happened, #{now.in_time_zone(zone).strftime("%a %-d %b, %-l:%M%P")}: #{happened}"
      converse!(conversation, lore, messages, box, now, instructions: REVISIT, intro: intro)

      lore.reload
      return if lore.check_in_at.nil? || lore.check_in_at == due

      Familiar::CheckIns.replan!(lore.user, now: now, armed: [lore])
    rescue StandardError => e
      Familiar::Errors.report(
        section: "check_in_review.revisit", exception: e, user: lore.user, extra: { lore_id: lore.id },
      )
    end

    # True when the row should still be asked about now. A review that fails
    # in any way says yes: the check-in goes out as it would have before, and
    # the turn that writes it can still choose to say nothing.
    def ask?(lore, now: Time.current)
      conversation = Familiar::CompanionRelay.conversation_for(lore.user)
      return true if conversation.nil?

      due      = lore.check_in_at
      messages = recent(conversation, lore)
      box      = Familiar::Compile::Toolbox.new(
        user: lore.user, conversation: conversation, messages: messages, now: now,
      )
      return true unless converse!(conversation, lore, messages, box, now)

      lore.reload
      return true if lore.check_in_at == due && lore.check_in_candidate?(now)

      # Moved rather than closed: it needs a job for its new time, placed
      # alongside everything else this person has waiting.
      Familiar::CheckIns.replan!(lore.user, now: now, armed: [lore]) if lore.check_in_at
      false
    rescue StandardError => e
      Familiar::Errors.report(
        section: "check_in_review", exception: e, user: lore.user, extra: { lore_id: lore.id },
      )
      true
    end

    # False when the model couldn't be reached or never settled.
    # rubocop:disable Naming/PredicateMethod -- it writes; the boolean is whether it finished
    def converse!(conversation, lore, messages, box, now, instructions: INSTRUCTIONS, intro: nil)
      client  = Familiar::Oracle::Client.new(model: Familiar::Compile::MODEL, reasoning_effort: nil)
      content = [intro, brief(lore, messages, now)].compact.join("\n\n")
      input   = [{ role: :user, content: content }]

      MAX_ROUNDS.times do
        result = client.stream(instructions: instructions, input: input, tools: schemas)
        Familiar::Compile.record_usage(result, conversation)
        return false unless result[:ok]

        calls = Array(result[:tool_calls])
        return true if calls.empty?

        input += calls.flat_map { |call|
          allowed = TOOLS.include?(call[:name].to_s)
          answer  = allowed ? box.call(call[:name], call[:arguments]) : "no such tool"
          [
            {
              type:      :function_call,
              call_id:   call[:call_id],
              name:      call[:name].to_s,
              arguments: JSON.generate(call[:arguments] || {}),
            },
            { type: :function_call_output, call_id: call[:call_id], output: answer.to_s },
          ]
        }
      end
      false
    end
    # rubocop:enable Naming/PredicateMethod

    def schemas
      Familiar::Compile::Toolbox.schemas.select { |schema| TOOLS.include?(schema[:name]) }
    end

    # The thread since the row was written, newest last, so "did this already
    # come up" is answerable from what is in front of it.
    def recent(conversation, lore)
      rows = conversation.messages.where(created_at: lore.created_at..).order(created_at: :desc)
      rows.limit(RECENT).to_a.reject { |message| Familiar::Compile.skip?(message) }.reverse
    end

    def brief(lore, messages, now)
      zone  = Familiar::Day.zone(lore.user)
      stamp = ->(time) { time&.in_time_zone(zone)&.strftime("%a %-d %b %Y") }
      dates = {
        "Noted"           => stamp.call(lore.created_at),
        "About a date"    => stamp.call(lore.relevant_at),
        "Last asked"      => stamp.call(lore.checked_in_at),
        "Due to be asked" => stamp.call(lore.check_in_at),
        "Watching for"    => Familiar::LoreWatch.label(lore),
      }.compact.map { |label, day| "#{label}: #{day}" }
      said = messages.map { |message|
        who = message.direction == "outbound" ? "Them" : "Familiar"
        when_said = message.created_at.in_time_zone(zone).strftime("%a %-d %b, %-l:%M%P")
        "##{message.id} [#{when_said}] #{who}: #{message.body.to_s.squish.truncate(300)}"
      }

      <<~TXT
        Today is #{stamp.call(now)}.

        The row, ##{lore.id} (#{lore.kind}, severity #{lore.severity}):
        #{lore.transcript(now)}

        #{dates.join("\n")}

        Said in their thread since it was noted:
        #{said.any? ? said.join("\n") : "(nothing)"}
      TXT
    end
  end
end
