module Familiar
  # The condition-side counterpart to Familiar::ReminderFirer. Called once from
  # ::Arcana::Casting.invoke for EVERY invocation the platform makes, so the first
  # thing it does is bail on any scope no lookout is attuned to.
  #
  # That used to be a static list of the five scopes the named conditions use.
  # Custom attunements can name any scope, so the bail set is now derived from the
  # lookouts that actually exist - cached, because the alternative is an indexed
  # query on every tesla telemetry ping. The cache is busted whenever a lookout is
  # created or settled (see Lookout), so a brand-new lookout is live at once
  # rather than up to the TTL later.
  module LookoutMatcher
    module_function

    SCOPE_CACHE_KEY = "familiar:lookout_scopes".freeze
    SCOPE_CACHE_TTL = 5.minutes

    def lookout_scopes
      Rails.cache.fetch(SCOPE_CACHE_KEY, expires_in: SCOPE_CACHE_TTL) {
        scopes = Lookout.active.distinct.pluck(:invoked_scope).compact
        scopes << CAR_SCOPE if car_travel_lookouts(Lookout.active).exists?
        scopes.uniq
      }
    end

    # The car reports its arrivals and departures on a scope of its own, which
    # nothing on `travel` hears - that one is the person. A travel lookout whose
    # attunement names the car (`source::tesla`) has asked for both, so the car's
    # reports reach it too, and its own terms decide which ones fire it.
    CAR_SCOPE = "tesla_travel".freeze

    def car_travel_lookouts(scope)
      scope.where(invoked_scope: "travel").where("attunement ILIKE ?", "%tesla%")
    end

    def bust_scope_cache!
      Rails.cache.delete(SCOPE_CACHE_KEY)
    end

    def dispatch(user, scope, raw_data)
      return if user.nil?

      scope = deploy_alias(scope.to_s, raw_data)
      return unless lookout_scopes.include?(scope)

      active   = Lookout.active.where(user_id: user.id)
      lookouts = active.where(invoked_scope: scope).to_a
      lookouts += car_travel_lookouts(active).to_a if scope == CAR_SCOPE
      return if lookouts.empty?

      payload = normalize_payload(raw_data)
      payload = Familiar::DeploySignal.with_commit(user, payload) if scope == "deploy"
      lookouts.each { |lookout| fire!(lookout, payload) if lookout.matches?(payload) }
    rescue StandardError => e
      # A lookout failing to match must never take down the invocation it's
      # riding on (a chore completion, an arrival). Report and move on.
      Familiar::Errors.report(
        section:   "lookout_matcher.dispatch",
        exception: e,
        user:      user,
        extra:     { scope: scope },
      )
    end

    # `remind_when` files a deploy lookout under scope `deploy`, but almost
    # nothing actually fires that scope. A deploy announces itself as a
    # `monitor` broadcast, so it has to be translated here or the lookout can
    # never be satisfied — prod lookout 4 sat unfired for two days, and lookout 10
    # slept through the 01:39 deploy on 07-31.
    #
    # What actually marks a deploy DONE is the app's own `startup` invocation: the
    # Spell fires `monitor` with a bare `deploy: "success"` the moment the new
    # Rails boots, and that's what flips the Deploy ActionEvent to Success. It
    # carries no `id` and no `channel`, which is precisely what an earlier
    # version of this guard demanded — so the one signal that reliably arrives
    # was the one being dropped.
    #
    # (The workflow's own "Finish Deploy" curl posts to /arcana/invoke/deploy, but
    # it fires while Puma is still restarting and comes back 502. Nothing
    # is attuned to that scope besides this, so success is single-sourced from
    # `startup` on purpose.)
    #
    # What a deploy payload MEANS - is this about one, did it work, which
    # commit was it - lives in Familiar::DeploySignal. Several shapes arrive for a
    # single deploy and none of them agree; this is only the routing.
    #
    # A FAILED deploy counts as finished: dropping it left a standing "ping me
    # on every deploy" lookout silent on exactly the deploys worth hearing about,
    # and the person reads silence as "still going". Only a deploy that hasn't
    # landed yet (`deploy:start`) is ignored.
    def deploy_alias(scope, raw_data)
      return scope unless scope == "monitor"
      return scope unless Familiar::DeploySignal.about_deploy?(raw_data)

      Familiar::DeploySignal.outcome(raw_data) ? "deploy" : scope
    end

    def normalize_payload(raw)
      return raw if raw.is_a?(Hash)
      return {} unless raw.respond_to?(:cast_attrs)

      base = raw.respond_to?(:attributes) ? raw.attributes.symbolize_keys : {}
      base.merge(raw.cast_attrs || {})
    end

    # ONE real-world event can announce itself several times, and a repeating
    # lookout has no way to tell that from the event happening again. Prod
    # 1320/1322/1323 were three notifications for a single deploy, 8 seconds
    # apart: the workflow's finish hook, then the app's own `startup` invocation
    # once per Puma worker as the new Rails came up.
    #
    # Nothing in the payloads ties them together - the startup invocation carries
    # no sha - so identity has to come from the clock. A deploy takes minutes,
    # so the same outcome twice inside this window is one deploy talking twice.
    #
    # Deliberately per-scope, and deliberately only deploy. Two chore
    # completions a second apart really are two, and collapsing those would
    # lose one.
    DEBOUNCE_WINDOWS = { "deploy" => 2.minutes }.freeze

    # What the window collapses, and what it must never collapse.
    #
    # This used to suppress everything inside the window on the theory that the
    # first signal was the workflow hook, the richest one. It frequently isn't:
    # `startup` fires the moment new Rails boots and usually wins the race.
    #
    # Prod 08-04 14:11 is what that costs. The deploy failed; Rails booted
    # anyway two seconds before cap died; `startup` reported success because
    # booting is all it can see; the workflow's failure hook - the only signal
    # that knew - landed inside the window and was dropped as a duplicate.
    # Byte said the deploy finished successfully and nothing ever corrected it.
    #
    # So the window collapses REPEATS, not contradictions. Three voices saying
    # success are one deploy; a failure after a success is the truth arriving
    # after a guess, and it has to get through.
    def debounced?(lookout, payload={})
      window = DEBOUNCE_WINDOWS[lookout.invoked_scope.to_s]
      return false if window.nil? || lookout.last_fired_at.nil?
      return false if lookout.last_fired_at <= window.ago

      signature_of(lookout, payload) == lookout.metadata.to_h["last_signature"]
    end

    # What makes two firings "the same news". For a deploy that's the OUTCOME -
    # not the sha, which only some of the signals carry, and not the payload,
    # which differs between them for one deploy.
    def signature_of(lookout, payload)
      return nil unless lookout.invoked_scope.to_s == "deploy"

      Familiar::DeploySignal.outcome(payload).to_s
    end

    # A second announcement moments after the first that says the OPPOSITE.
    # Marked as such because otherwise the thread carries two contradictory
    # lines two seconds apart with nothing to say which one is current - and
    # the one that's wrong is the one they read first.
    #
    # Deliberately not part of the template: this is about the pair of
    # messages, not about what either of them says, and it has to work on a
    # lookout whose wording someone has since rewritten.
    def correcting?(lookout, payload)
      window = DEBOUNCE_WINDOWS[lookout.invoked_scope.to_s]
      return false if window.nil? || lookout.last_fired_at.nil? || lookout.last_fired_at <= window.ago

      previous = lookout.metadata.to_h["last_signature"].to_s
      previous.present? && previous != signature_of(lookout, payload)
    end

    def fire!(lookout, payload={})
      return if debounced?(lookout, payload)
      return held_back!(lookout) unless condition_met?(lookout)

      if lookout.notify_user_id
        fire_cross_user!(lookout, payload)
      else
        fire_self!(lookout, payload)
      end

      # One-shot lookouts go terminal (fired_at) so `active` drops them and
      # they never re-fire. Repeating lookouts only stamp last_fired_at and
      # stay active for the next occurrence.
      stamp = { last_fired_at: Time.current }
      stamp[:fired_at] = Time.current if lookout.one_shot
      # Remembered so the next signal inside the window can be told apart from
      # a repeat of this one.
      signature = signature_of(lookout, payload)
      stamp[:metadata] = lookout.metadata.to_h.merge("last_signature" => signature) if signature
      lookout.update!(stamp)
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.fire",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id },
      )
    end

    # The rest of the rule, asked the moment the thing happens. An answer that
    # can't be had goes ahead, the same as a reminder's: a redundant nudge is
    # noise, and one that silently never comes can't be told from one that
    # was never set.
    def condition_met?(lookout)
      ScheduleCondition.met?(lookout.condition, user: lookout.user)
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.condition",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id, condition: lookout.condition },
      )
      true
    end

    # Not this time. The lookout stays armed - a one-shot included, because the
    # thing it waits for is the event AND the rest of the rule, and only half
    # of that happened.
    #
    # It leaves the same small chip a skipped reminder does, so a condition
    # that is quietly wrong can be seen being wrong. At most one an hour per
    # lookout: a garage gated to the night opens a dozen times a day, and a chip
    # for every one of them is a feed nobody asked for.
    SKIP_NOTE_EVERY = 1.hour

    def held_back!(lookout)
      meta = lookout.metadata.to_h
      last = (Time.zone.parse(meta["last_skip_noted_at"].to_s) rescue nil)
      return if last && last > SKIP_NOTE_EVERY.ago

      ScheduleCondition.announce_skip!(
        user:         lookout.user,
        conversation: lookout.conversation,
        condition:    lookout.condition,
        subject:      lookout.body.to_s.truncate(60),
      )
      lookout.update!(metadata: meta.merge("last_skip_noted_at" => Time.current.iso8601))
    end

    def fire_self!(lookout, payload={})
      conversation = lookout.conversation
      user         = lookout.user

      case lookout.kind
      when "action"
        run_action!(lookout)
      when "cancel"
        cancel_reminder!(lookout)
      when "timer"
        start_timer!(lookout)
      when "alarm"
        sound_alarm!(lookout)
      when "prompt"
        if lookout.banner?
          banner!(lookout, payload)
        elsif templated?(lookout)
          announce!(lookout, payload)
        else
          Familiar::CompanionDelivery.deliver_prompt(
            user:         user,
            conversation: conversation,
            seed:         self_seed(lookout, payload),
            metadata:     { kind: "familiar_invocation", hidden: true, source: "lookout", lookout_id: lookout.id },
          )
        end
      else
        said = Familiar::Template.render(
          lookout.body, Familiar::LookoutMessage.variables(lookout, payload),
          user: user, conversation: conversation
        )
        Familiar::CompanionDelivery.deliver_plain(
          user:         user,
          conversation: conversation,
          text:         "Reminder: #{said}",
          metadata:     { kind: "familiar", source: "lookout", lookout_id: lookout.id },
          push_title:   said,
        )
      end
    end

    # A repeating lookout is a FEED, and a feed doesn't need composing.
    #
    # Every fire of one costs a whole model turn - prompt, tool schemas, the
    # lot - to produce a sentence whose entire content is "that happened
    # again". The Claude-list lookout fired 64 times in one day, about a third of
    # the day's spend, and found 64 different ways to say another item landed
    # without ever naming the item.
    #
    # A one-shot is the opposite case and keeps its turn: it fires once, at a
    # moment that matters, often mid-conversation, and what it says is worth
    # writing.
    def templated?(lookout)
      !lookout.one_shot
    end

    def announce!(lookout, payload)
      text = Familiar::LookoutMessage.for(lookout, payload)
      text = "Correction — #{text}" if correcting?(lookout, payload)
      Familiar::CompanionDelivery.deliver_plain(
        user:         lookout.user,
        conversation: lookout.conversation,
        text:         text,
        metadata:     { kind: "familiar", source: "lookout", lookout_id: lookout.id },
        # Glyph and all: on a deploy it's the outcome, and the lock screen is
        # exactly where reading that first is worth something.
        push_title:   text,
      )
    end

    # The same rendered line as `announce!`, as a banner rather than a message.
    def banner!(lookout, payload)
      icon, text = Familiar::Notice.split_glyph(Familiar::LookoutMessage.for(lookout, payload))
      text = "Correction — #{text}" if correcting?(lookout, payload)
      Familiar::Notice.post!(
        user:         lookout.user,
        conversation: lookout.conversation,
        body:         text,
        icon:         icon,
        metadata:     { source: :lookout, lookout_id: lookout.id },
      )
    end

    # An automation hanging off a condition. Deliberately no model anywhere on
    # this path: the scope is resolved when the lookout is SET, so firing it is an
    # Arcana invocation and a receipt chip. A delay hands off to a Sidekiq job rather
    # than sleeping, so the invocation that matched returns immediately and the
    # rest of the lookouts on that event still get their turn.
    def run_action!(lookout)
      return LookoutActionWorker.perform_in(lookout.run_delay.seconds, lookout.id) if lookout.run_delay.positive?

      run_action_now!(lookout)
    end

    # Fires the scope and leaves a trace. Shared with the delayed worker, which
    # re-checks the lookout is still live before calling it.
    def run_action_now!(lookout)
      return run_sequence!(lookout) if lookout.runs_sequence?

      calls = lookout.run_calls
      return run_calls!(lookout, calls) if calls.any?

      scope = lookout.run_scope
      return if scope.blank?

      ::Arcana.invoke(lookout.user, scope.to_sym, {}, auth: :familiar, auth_id: lookout.user_id)
      action_chip(lookout)
    end

    # A ritual, or steps that only this lookout holds. A saved ritual is looked
    # up by id when it fires, so an edit since the lookout was set is what runs;
    # one that has been deleted or switched off says so rather than doing
    # nothing where they'd expect something.
    def run_sequence!(lookout)
      conversation = lookout.conversation
      return if conversation.nil?

      if lookout.run_ritual_id
        ritual = Ritual.where(user_id: lookout.user_id).find_by(id: lookout.run_ritual_id)
        return Familiar::Rituals.run!(ritual, conversation: conversation) if ritual&.enabled?

        name = ritual&.name || lookout.run_spell_name || "that ritual"
        why  = ritual ? "it's turned off" : "it's been deleted"
        return Familiar::CompanionDelivery.deliver_plain(
          user:         lookout.user,
          conversation: conversation,
          text:         "Didn't run **#{name}** #{lookout.metadata.to_h["human_when"]} - #{why}.".squish,
          metadata:     { kind: "familiar", source: "lookout", lookout_id: lookout.id },
        )
      end

      Familiar::ProposalBuilder.run_markers!(
        user:         lookout.user,
        conversation: conversation,
        markers:      Ritual.new(steps: lookout.run_steps).markers,
        body:         lookout.body.to_s.presence || "Running #{lookout.run_spell_name}.",
      )
    end

    # A talent called with its arguments: the same no-model path a scheduled
    # talent call takes, which posts its own receipt and any answer it gives.
    def run_calls!(lookout, calls)
      conversation = lookout.conversation
      return if conversation.nil?

      Familiar::ProposalBuilder.run_markers!(
        user:         lookout.user,
        conversation: conversation,
        markers:      calls,
        body:         lookout.body.to_s.presence || "Running #{lookout.run_spell_name}.",
      )
    end

    # A countdown instead of a sentence. The alarm at the end IS the message,
    # so nothing is said here beyond the chip that says a timer started - and
    # the label is the lookout's own text, which is what puts a name on the
    # countdown chip rather than an anonymous clock.
    def start_timer!(lookout)
      seconds = lookout.timer_seconds
      return if seconds < 1

      # Anchored to now, not to whatever they last typed: a lookout fires because
      # something HAPPENED, which has nothing to do with the conversation.
      Familiar::Timers.create!(
        user:         lookout.user,
        seconds:      seconds,
        label:        lookout.body.to_s.strip.presence,
        conversation: lookout.conversation,
      )
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.start_timer",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id },
      )
    end

    # Rings rather than counting down. Nothing is posted here: the alarm speaks
    # for itself when it goes off a second later (Familiar::Timers.on_fired), and
    # saying it twice would put the notification in the thread before the noise.
    # The thing they said to stop has happened, so stop it.
    #
    # It says so out loud rather than going quiet. Somebody who asked to be
    # nudged every half hour notices the nudges stopping either way, and the
    # difference between "it worked" and "it broke" is one sentence.
    def cancel_reminder!(lookout)
      return cancel_cycle!(lookout) if lookout.cancels_cycle_id.present?

      reminder = FamiliarReminder.find_by(id: lookout.cancels_reminder_id)
      return if reminder.nil? || reminder.cancelled_at.present?

      reminder.update!(cancelled_at: Time.current)
      Familiar::CompanionDelivery.deliver_plain(
        user:         lookout.user,
        conversation: lookout.conversation,
        text:         "#{Familiar::LookoutCondition.past_phrase(lookout) || "That's done"}, so I've stopped the check-ins.",
        metadata:     {
          "kind"        => "familiar",
          "source"      => "lookout_cancel",
          "lookout_id"  => lookout.id,
          "reminder_id" => reminder.id,
        },
        push_title:   "Stopped: #{reminder.body.to_s.first(40)}",
      )
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.cancel_reminder",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id },
      )
    end

    # Same event, a cycle instead of a reminder: the block that's counting, its
    # break, and any card still offering the next one all come down together.
    def cancel_cycle!(lookout)
      Familiar::TimerCycle.stop_cycle!(
        lookout.user,
        lookout.cancels_cycle_id,
        lookout.conversation,
        # The condition as something that HAPPENED, never `lookout.body` - that
        # holds the ahead-of-time phrasing, which is what put "when the print
        # finishes - I've stopped the check-ins." in front of somebody.
        Familiar::LookoutCondition.past_phrase(lookout),
      )
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.cancel_cycle",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id },
      )
    end

    def sound_alarm!(lookout)
      Familiar::Alarms.ring!(lookout)
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "lookout_matcher.sound_alarm",
        exception: e,
        user:      lookout.user,
        extra:     { lookout_id: lookout.id },
      )
    end

    def action_chip(lookout)
      conversation = lookout.conversation
      return if conversation.nil?

      name = lookout.run_spell_name.presence || lookout.run_scope
      when_ = lookout.run_delay.positive? ? " (#{lookout.run_delay}s after)" : ""
      msg = conversation.messages.create!(
        user:         lookout.user,
        direction:    :inbound,
        state:        :delivered,
        body:         "Fired **#{name}**#{when_} ⚡",
        metadata:     {
          "kind"        => "familiar_activity",
          "talent_name" => "invoke_spell",
          "ok"          => true,
          "source"      => "lookout",
          "lookout_id"  => lookout.id,
          "detail"      => lookout.metadata.to_h["human_when"].to_s.presence,
        }.compact,
        delivered_at: Time.current,
      )
      MonitorChannel.broadcast_to(lookout.user, { id: :familiar, channel: :familiar, data: { kind: :message, message: msg.as_wire } })
    end

    # The stored body says what to tell them; for a deploy the OUTCOME is the
    # news, and "it finished" is a very different message from "it failed".
    # Without this the seed is the same either way and Familiar has to guess —
    # which, on a lookout that now fires for failures too, means guessing wrong
    # half the time it matters.
    def self_seed(lookout, payload)
      body = Familiar::Template.render(
        lookout.body, Familiar::LookoutMessage.variables(lookout, payload),
        user: lookout.user, conversation: lookout.conversation
      )
      return body unless lookout.invoked_scope == "deploy"

      data    = Familiar::DeploySignal.indifferent(payload)
      outcome = Familiar::DeploySignal.outcome(data)
      return body if outcome.nil?

      sha  = data[:sha].to_s.strip.first(7).presence
      note = data[:message].to_s.strip.presence
      [
        outcome == :success ? "The deploy just finished successfully." : "The deploy just FAILED.",
        ("Commit #{sha}." if sha),
        ("What shipped: \"#{note}\"." if note),
        # Quoted and attributed, because the bare imperative ran straight into
        # the stored body and read as one instruction: "Tell them, in your own
        # voice: let you know the deploy finished" got answered with "Yep, sent
        # it along" - the model takes itself for the messenger and
        # reported back on the errand instead of doing it.
        "What they asked for was: \"#{body}\". Say it to them in your own voice.",
        ("Lead with the fact that it failed - that's the part they need." if outcome == :failed),
      ].compact.join(" ")
    end

    # A cross-user lookout ("whenever I add to our Agenda, let them know")
    # delivers to notify_user's companion, framed as coming from the owner.
    # A lookout aimed at somebody ELSE is a message from whoever set it, waiting
    # on a condition instead of a clock. Same delivery as an immediate relay
    # and as a cross-user reminder (see Familiar::CompanionRelay#pass_along!):
    # bridged, so the recipient's copy carries the sender's companion and the
    # sender gets the copy that says it went.
    #
    # LookoutMessage.for is what the self path already renders, so the wording -
    # template, glyph, appended detail - is identical whoever it reaches.
    def fire_cross_user!(lookout, payload)
      recipient = lookout.notify_user
      return if recipient.nil?

      Familiar::CompanionRelay.pass_along!(
        from:              lookout.user,
        to:                recipient,
        text:              Familiar::LookoutMessage.for(lookout, payload),
        from_conversation: lookout.conversation,
      )
    end
  end
end
