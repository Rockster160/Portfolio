module Familiar
  module Oracle
    # Hands Familiar the attunement syntax reference, plus every attunement already
    # running on the person's own spells.
    #
    # The examples are the point, and they answer two different questions.
    #
    # WHAT EXISTS. The invocation surface is much wider than the app: `/arcana/webhook`
    # takes the scope off the request, so Home Assistant sensors, buttons,
    # cameras and doorbells all arrive as ordinary attuned spells under scopes no
    # app code declares. Nothing else Familiar can read mentions them - the
    # `attuned_spells` context section only carries `familiar_visible` spells, which
    # is 20 of 411 here - so without searching these attunements, an integration is
    # invisible and gets answered with "I don't have that wired".
    #
    # HOW TO WRITE ONE. What stops an attunement from parsing cleanly and then
    # never firing is using a key that doesn't exist in that scope's payload -
    # or a VALUE the scope has never fired with, which is the same silence one
    # level deeper.
    #
    # Worked examples off the person's own spells were the only source for
    # either, and they're a thin one: the appliances all arrive on a spell whose
    # entire attunement is the bare word `hass-trigger`, so no example anywhere
    # contains the word "washer", "dryer", or the keys they're told apart by.
    # Asked to watch the dryer, the model searched, found the `laundry` scope
    # (which is a BUTTON, and only ever fires a start), and set a lookout that
    # could never fire. Twice.
    #
    # So the observed payloads go in the answer as well: `payloads` is what each
    # scope really carries, keys and known values both, learned off the live bus
    # by Familiar::InvocationShapes. `devices` is the house roster, because a device
    # NAME is a value rather than a key and appears nowhere in any spell.
    #
    # A ROUND-TRIP talent like ContextTalent and SummonsTalent. Deliberately not in the
    # always-on prompt: the guide is a few thousand tokens and matters on the
    # rare turn where someone wants to watch something unusual.
    class AttunementTalent
      NAME = :read_attunement_guide

      GUIDE_PATH = Rails.root.join("docs/arcana_attunement_syntax.md").freeze

      # Enough examples to see the patterns without spending the turn budget on
      # a listing. Scoped ones come first when a scope is named.
      MAX_EXAMPLES = 40

      # Search hits are the answer to a question, not background, so they get
      # their own smaller budget and sit apart from the general sample.
      MAX_MATCHES = 12

      # Words that match everything and therefore mean nothing as search terms.
      STOPWORDS = %w[the a an my our is are was when if of at on in to for and or me].freeze

      COPY_KEYS = "Build the attunement out of `payloads` for the scope you picked - those are the " \
                  "keys and values the invocation REALLY carries. A key or a value that isn't there " \
                  "parses fine and never fires. Where a field lists its values, use one of them " \
                  "verbatim; a scope named after the thing is not evidence it reports what you " \
                  "want, and a plausible-sounding value is the commonest dead lookout there is.".freeze

      UNSEARCHED = "If nothing here uses the scope you need, ask what the thing you're watching " \
                   "is called instead of guessing.".freeze

      # Spelling out how to read an empty vs non-empty `matches`, because the
      # failure this talent exists to fix is the model deciding for itself that
      # something isn't wired.
      SEARCHED = "`matches` is what mentions what you searched for: if it has anything in it, " \
                 "that thing IS watchable and its attunement shows you the scope and keys to build " \
                 "on - say yes and build the watch. Only an EMPTY `matches` means nothing here " \
                 "knows about it, and then say that plainly and ask what it's called.".freeze

      # Arriving and leaving anywhere has its own named condition, and the raw
      # travel scopes here are exactly what it exists to keep out of a lookout.
      TRAVEL_WORDS = /arriv|depart|leav|travel|\bcar\b|phone/i
      TRAVEL = "Every arrival or departure ANYWHERE - the phone, the car or both - is " \
               "remind_when with when: \"travel\" (target phone, car or both), not an attunement " \
               "from here. Its `text` can be a template: {{ source }} (phone / tesla), " \
               "{{ action }} (arrived / departed) and {{ location }}.".freeze

      DESCRIPTION = <<~TXT.freeze
        The Arcana attunement syntax, an index of every kind of event that fires
        here, and the attunements already running on this person's spells as
        worked examples.

        Two jobs:

        1. **Finding out whether something is watchable at all.** Pass `about`
           with what they described - "doorbell", "front door", "camera",
           "printer", "kennel" - and you get back the real spells whose
           name, description or attunement mentions it. Far more than app data
           fires through here: house sensors, buttons, cameras, doorbells and
           anything else an integration posts in all arrive as attuned spells, and
           none of it is listed anywhere else you can see. **So call this before
           telling anyone you can't watch something.**
        2. **Writing the attunement once you know it's there.** `payloads` is
           what each kind of event REALLY carries - its fields, and for the
           fields with a knowable set, the exact values they take
           (`type (string: start | stop)`). Build the attunement out of that.
           A key or a value that isn't in there parses fine and then never
           fires, and they'd have no way to know. `devices` is the house
           roster: an appliance or sensor is named in an attunement as a VALUE,
           so that's the only place its name appears. Call this before every
           `remind_when` or `alarm` with `when: "custom"`.

           A scope named after the thing you want is NOT evidence it reports
           what you want. Check which values it has actually fired with.

        `scope` pulls one kind of event's examples to the front when you already
        know which you want ("item" for lists, "hass-sensor" for house sensors).
        Both arguments are optional - null for the whole picture.
      TXT

      def self.schema
        {
          type:        :function,
          name:        NAME,
          description: DESCRIPTION.strip.gsub(/\s*\n\s*\n\s*/, " ").gsub(/\s+/, " "),
          strict:      true,
          parameters:  {
            type:                 :object,
            properties:           {
              about: {
                type:        [:string, :null],
                description: "What they described, in their words (\"doorbell\", \"front door camera\"). " \
                             "Searches spell names, descriptions and attunements. Null to skip the search.",
              },
              scope: {
                type:        [:string, :null],
                description: "Arcana scope to pull examples for (e.g. \"item\", \"hass-sensor\"). Null for all.",
              },
            },
            required:             [:about, :scope],
            additionalProperties: false,
          },
        }
      end

      def initialize(user, conversation)
        @user         = user
        @conversation = conversation
      end

      # Returns the JSON string handed back as the function_call_output.
      def call(args)
        args  = {} unless args.is_a?(Hash)
        scope = (args["scope"] || args[:scope]).to_s.strip.presence
        about = (args["about"] || args[:about]).to_s.strip.presence
        rows  = candidates

        JSON.generate({
          syntax:   guide,
          scopes:   scope_index(rows),
          payloads: payloads,
          devices:  devices,
          matches:  (matches(rows, about) if about),
          examples: examples(rows, scope),
          next:     next_step(about),
        }.compact)
      rescue StandardError => e
        Familiar::Errors.report(
          section:   "oracle.attunement_talent",
          exception: e,
          user:      @user,
          extra:     { conversation_id: @conversation&.id },
        )
        JSON.generate(error: "couldn't read the attunement guide")
      end

      private

      def guide
        File.read(GUIDE_PATH)
      rescue StandardError
        "Attunement syntax: scope:key:value, whitespace-separated terms all match, " \
        "values are case-insensitive substrings, /regex/ and ANY(a b) supported, " \
          "a leading - excludes a term, near(lat lng 200m) matches a payload's lat/lng."
      end

      # Every attuned spell the person can reach. Sigil spells are dropped -
      # their "attunement" is a type signature, not an event pattern.
      def candidates
        rows = @user.accessible_spells.active.enabled.where.not(attunement: [nil, ""])
        rows = rows.select(:id, :name, :attunement, :description).to_a
        rows.reject { |spell| spell.attunement.to_s.match?(/\Asigil\(/i) }
      end

      # What kinds of event fire here at all, and how much is already listening
      # to each. This is the only place the integration-fed scopes show up -
      # `hass-sensor` and friends exist because Home Assistant posts them, so
      # nothing in the app declares them and no other context section can name
      # them. Without this the model can only search for scopes it's already
      # heard of.
      def scope_index(rows)
        scopes = rows.filter_map { |spell| ::Arcana::AttunementMatch.scope_of(spell.attunement) }
        scopes.tally.sort_by { |scope, count| [-count, scope] }.to_h
      end

      # Spells whose name, description or attunement mentions what they
      # described. The bridge between "the doorbell" and `hass-sensor:location:
      # doorbell` - a scope name alone is unguessable from the outside.
      def matches(rows, about)
        needles = about.downcase.scan(/[a-z0-9]+/).reject { |w| STOPWORDS.include?(w) }
        return [] if needles.empty?

        scored = rows.filter_map { |spell|
          haystack = "#{spell.name} #{spell.description} #{spell.attunement}".downcase
          hits     = needles.count { |n| haystack.include?(n) }
          [hits, spell] if hits.positive?
        }
        best = scored.sort_by { |hits, spell| [-hits, spell.name.to_s] }.first(MAX_MATCHES)
        best.map { |_, spell| describe(spell) }
      end

      # Real attunements off the person's own spells. A spell's description says
      # what it's for, which is what makes an example readable rather than a
      # string of colons.
      def examples(rows, scope)
        prioritize(rows, scope).first(MAX_EXAMPLES).map { |spell| describe(spell) }
      end

      def describe(spell)
        { attunement: spell.attunement, does: spell.description.presence || spell.name }
      end

      # What each scope's payload really looks like, off the live bus. This is
      # the authoritative half of the answer - the worked examples show the
      # SHAPE of the syntax, this shows the fields that exist and, where a field
      # has a knowable set, the values it takes: `type (start | stop)`.
      def payloads
        Familiar::InvocationShapes.for_user(@user).to_h { |row| [row[:scope], row[:fields]] }
      rescue StandardError
        {}
      end

      # The house roster. A device is identified in an attunement by its NAME,
      # which is a value and so appears in no spell, no scope index and no
      # example - the one place it exists is what the sensors have reported.
      # Without this, "the dryer" is unfindable and gets guessed at.
      def devices
        rows = Familiar::DeviceStates.for_user(@user)
        return nil if rows.empty?

        {
          names: rows.pluck(:device).sort,
          note:  "House devices report under these names. An attunement names one as a VALUE - " \
                 "check `payloads` for which scope and key carries it.",
        }
      rescue StandardError
        nil
      end

      # Same-scope attunements first: they're the ones whose key paths transfer.
      def prioritize(rows, scope)
        return rows if scope.blank?

        wanted = scope.to_s.downcase
        rows.partition { |spell| ::Arcana::AttunementMatch.scope_of(spell.attunement) == wanted }.flatten
      end

      def next_step(about)
        step = "#{COPY_KEYS} #{about.blank? ? UNSEARCHED : SEARCHED}"
        about.to_s.match?(TRAVEL_WORDS) ? "#{TRAVEL} #{step}" : step
      end
    end
  end
end
