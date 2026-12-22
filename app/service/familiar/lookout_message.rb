module Familiar
  # What a fired lookout SAYS, when it's delivered without a model in the loop.
  #
  # Split out from Familiar::LookoutMatcher, which owns the other question: which
  # lookout fires, and how its state advances afterwards.
  #
  # The body is a Liquid template (see Familiar::Template). A plain sentence is
  # still a plain sentence - most of them are, and one with no markup in it
  # never touches Liquid - but the moment it carries `{{ }}` or `{% %}` it's
  # rendered against what the invocation sent, which is what makes "strip the >
  # off the list item" and "say one thing on a failed deploy and another on a
  # good one" things the person can write themselves instead of things that
  # have to be shipped.
  #
  # Only the REPEATING form comes through here. A one-shot lookout fires once, at
  # a moment that matters, and what it says is worth a model turn; a repeating
  # one is a feed, and a feed doesn't need composing.
  module LookoutMessage
    module_function

    # A deploy's news is its OUTCOME, and "it finished" is not the same message
    # as "it failed". This used to be built in Ruby and ignore the stored body
    # entirely, which meant the one lookout whose wording mattered most was the
    # one nobody could edit. It's now just a template - the default a deploy
    # lookout is created with, and editable like any other.
    DEPLOY_DEFAULT = <<~LIQUID.strip.freeze
      {% if outcome == "failed" %}❌ Deploy FAILED{% else %}🚀 Deploy finished successfully{% endif %}{% if sha %} — {{ sha }}{% endif %}{% if message %} "{{ message }}"{% endif %}
    LIQUID

    def for(lookout, payload={})
      body = body_for(lookout)
      rendered = Familiar::Template.render(
        body,
        variables(lookout, payload),
        user:         lookout.user,
        conversation: lookout.conversation,
      )
      # A template writes its own line, glyph and all. A plain sentence still
      # gets the detail appended, because that's the half that went missing on
      # all sixty-four of them - pings saying an item landed, never which one.
      return rendered if Familiar::Template.templated?(body)

      # A detail the line already says is noise, not information. Every one of
      # Whisper's events is NAMED "Whisper" and only the notes say which, so a
      # lookout on her waking up went out as `🐶 Whisper's up — "Whisper"`. The
      # append exists to name what CHANGED; when the sentence already named it,
      # there is nothing left for it to add.
      detail = payload_detail(payload)
      detail = nil if detail && rendered.downcase.include?(detail_name(payload).downcase)
      detail = nil if detail && restates_match?(lookout, payload)
      # Terminal punctuation is dropped to make room for the detail, so with no
      # detail to make room for it stays. A sentence nothing is being added to
      # goes out as it was written - and "🐶 Whisper's up" is a colder line than
      # "🐶 Whisper's up!" to anyone whose companion runs on exclamation marks.
      return rendered if detail.nil?

      "#{rendered.sub(/[.!]+\z/, "")} — #{detail}"
    end

    # A deploy lookout whose body doesn't mention the outcome can't report the
    # outcome, and the outcome is the entire news. Rather than let one read
    # "Ping me when a deploy finishes" on a deploy that broke, a deploy lookout
    # with no logic in its body falls back to the default that has some. Write
    # a template of your own and it's used as written, like any other.
    def body_for(lookout)
      body = lookout.body.to_s.strip
      return body unless lookout.invoked_scope == "deploy"
      return body if Familiar::Template.templated?(body)

      DEPLOY_DEFAULT
    end

    # Everything a lookout template can reach, on top of Familiar::Template's base
    # context. The whole invocation payload is exposed by its own keys, so
    # `{{ list }}` and `{{ section }}` work on a list item without this knowing
    # anything about lists - plus the two things worth naming outright.
    # Seven characters is how a commit is named everywhere else, and a
    # forty-character hash on a lock screen is a wall that pushes the message
    # off the end. The full one stays reachable as `full_sha`.
    SHORT_SHA_LENGTH = 7

    def variables(lookout, payload)
      data = payload.is_a?(Hash) ? payload.with_indifferent_access : {}.with_indifferent_access
      sha  = data[:sha].to_s.strip
      derived = {
        # What changed, wherever the invocation chose to put it.
        "name"     => detail_name(payload),
        # :success / :failed on a deploy, blank elsewhere. The logic gate.
        "outcome"  => Familiar::DeploySignal.outcome(data).to_s,
        # Its own body.
        "lookout"  => lookout.body.to_s,
        "sha"      => sha.first(SHORT_SHA_LENGTH),
        "full_sha" => sha,
      }
      # A blank derived value is DROPPED rather than passed as "" - an empty
      # string is TRUTHY in Liquid, so `{% if sha %}` would render its branch
      # (and a dangling em dash) for a signal that carried no sha at all. Only
      # these are compacted; a `false` the invocation genuinely sent is its own
      # answer and stays.
      data.to_h.except("sha").merge(derived.compact_blank)
    end

    # A detail that only repeats a value the lookout is MATCHING ON hasn't
    # changed and never will: being that value is why this fired at all, so it
    # is the same word on every firing. The condition restated, not news.
    #
    # An `event` lookout is always in that shape - the payload's name IS the
    # event name its attunement names, so there was nothing the append could
    # ever add, and a lookout pointed at another person sent them the internal
    # name of the event as though it were part of the message.
    #
    # Checked against the attunement rather than the scope, because the same
    # lookout on a free-form key is carrying real news: a shared-agenda lookout
    # matches only on the action, and what landed on the calendar is the point.
    def restates_match?(lookout, payload)
      name = detail_name(payload).to_s.downcase.strip
      return false if name.blank?

      ::Arcana::AttunementMatch.required_values(lookout.attunement).any? { |want| want.downcase == name }
    end

    # What actually changed, when the invocation carries it.
    def payload_detail(payload)
      name = detail_name(payload)
      name.present? ? "\"#{name.truncate(80)}\"" : nil
    end

    def detail_name(payload)
      return "" unless payload.is_a?(Hash)

      data = payload.with_indifferent_access
      [data[:name], data[:title], data[:body]].filter_map { |v| v.to_s.strip.presence }.first.to_s
    end
  end
end
