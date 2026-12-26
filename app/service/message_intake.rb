# The one path a message FROM the person takes into a conversation, whether
# they typed it in the PWA or piped it in from the Mac CLI.
#
# Everything that makes a typed message behave the way it does lives here: the
# armed-stash capture, the timer fast path, the sleep queue, the pet's
# turn-started face, and the handoff to Familiar. It's a service rather than
# controller privates so a message can't behave differently depending on where
# it came from — a CLI "5m pasta" gets the same instant timer the PWA does, and
# one sent while Familiar is asleep queues rather than vanishing.
#
# Slash commands are deliberately NOT here: they act on the conversation record
# itself (rename, archive, fork) and belong to the surface that can render their
# acknowledgement. FamiliarController handles those before it calls this. What DOES
# live here is the rule for what a leading "/" or "." means, because two callers
# need the same answer and one of them is the Mac CLI, which never sees the
# controller.
class MessageIntake
  MONITOR_CHANNEL = :familiar

  # Every verb a slash command can start with — the ones FamiliarController answers
  # itself, plus the ones that fall through to the Mac's meta handler. It has to
  # be the whole list, because of what it gates in a Familiar thread: a "." in
  # front of anything NOT on it goes to Incantation, so a verb missing here is a
  # slash command that silently turns into a spoken one. Mirrors COMMANDS in
  # app/javascript/src/pages/familiar/slash_commands.js.
  SLASH_VERBS = (
    "abort adopt archive audit familiar cd clear compact continue feature fork help j " \
      "speak join listen mode new pwd q rename reset sessions switch today unwatch " \
      "wait waits watch watches"
  ).split.freeze

  # Say the rest of this to Incantation, from any thread. The explicit form, and
  # outside a Familiar thread the only one: a terminal is full of leading dots
  # (`./deploy`, `.env`, a relative path) and none of them are house commands.
  SPEAK_VERBS = %w[j speak].freeze

  # "/" always means a slash command, known verb or not — an unknown one is the
  # Mac's to answer or refuse. "." is the mobile-friendly prefix (the period is
  # closer to the space bar than the slash) and it only counts for a verb we
  # actually know, because in a Familiar thread everything else after a dot
  # belongs to Incantation.
  def self.slash_command?(body)
    text = body.to_s.strip
    return true if text.start_with?("/")
    return false unless text.start_with?(".")

    SLASH_VERBS.include?(verb_of(text))
  end

  # "/j garage door open". A bare "/j" is NOT one — there is nothing to say, and
  # FamiliarController answers that with a usage line instead.
  def self.speak_command?(body)
    verb, rest = split_command(body)
    SPEAK_VERBS.include?(verb) && rest.present?
  end

  # A dot in front of ordinary words: straight to Incantation, exactly as if it had
  # been said out loud in the room. FAMILIAR THREADS ONLY (see #for_speak?) — the
  # shortcut is for talking to the house mid-conversation, and a Claude, cursor
  # or bash thread is somewhere a dot means something else entirely.
  def self.speak_aside?(body)
    body.to_s.strip.start_with?(".") && !slash_command?(body)
  end

  # What Incantation is actually given: our routing marker, whichever one was used,
  # is not part of what they said. The bare dot is stripped for the
  # conversation-wide :speak mode too, where someone may well type one out of
  # habit.
  def self.speak_words(body)
    verb, rest = split_command(body)
    return rest if SPEAK_VERBS.include?(verb)

    body.to_s.strip.delete_prefix(".").strip
  end

  # The verb and everything after it, for a "/" or "." prefixed line.
  def self.split_command(body)
    text = body.to_s.strip
    return ["", ""] unless text.start_with?("/") || text.start_with?(".")

    verb, rest = text[1..].to_s.strip.split(/\s+/, 2)
    [verb.to_s.downcase, rest.to_s.strip]
  end

  def self.verb_of(text)
    split_command(text).first
  end

  # "Idea: ..." and "Note: ..." say where a message goes before anything has
  # to read it. A word with a colon rather than a "/" because these are typed
  # the way a person writes a note to themselves, and the word has to be the
  # whole first thing: "my idea: ..." is a sentence about an idea, not a filing.
  FILING_RX = /\A\s*(idea|note)\s*:\s*(\S.*)\z/im

  # [:idea, "the rest"], [:note, "the rest"], or nil.
  def self.filing(body)
    match = body.to_s.match(FILING_RX)
    return nil if match.nil?

    [match[1].downcase.to_sym, match[2].strip]
  end

  # Returns the persisted outbound message, or nil for a blank body.
  def self.call(**)
    new(**).call
  end

  # Put a message that already exists back through dispatch — the retry on a
  # failed bubble. Nothing is re-parsed and nothing is re-created: the stash
  # capture and the timer fast path already had their turn when it was typed,
  # and running them again would log the same thing twice.
  def self.redispatch!(message)
    new(
      user:         message.user,
      conversation: message.conversation,
      body:         message.body,
    ).send(:dispatch!, message)
    message
  end

  def initialize(
    user:,
    conversation:,
    body:,
    metadata: {},
    created_at: nil,
    attachment_signed_ids: [],
    reply_to: nil)
    @user                  = user
    @conversation          = conversation
    @body                  = body.to_s.strip
    @metadata              = metadata || {}
    @created_at            = created_at || Time.current
    @attachment_signed_ids = Array(attachment_signed_ids).compact_blank
    @reply_to              = reply_to
  end

  # Whether `call` handed the message on to a turn whose reply is still to come. False for
  # everything answered on the spot (a timer, the alarm, a filing, the stash) and for a message
  # held or failed while Familiar sleeps, so a caller waiting on the reply knows there is none.
  def turn?
    @turn == true
  end

  def call
    # An image with no caption is a real message — only a genuinely empty send
    # (no text AND no attachments) is a no-op.
    return nil if (@body.empty? && @attachment_signed_ids.empty?) || @conversation.nil?

    # The client mints a `local_id` per composed message and its outbound queue
    # retries on any uncertain outcome — a dropped response, a PWA backgrounded
    # mid-send, a double-fired tap. That retry is BY DESIGN. What was missing is
    # the other half of the contract, which queue.js has always stated we hold:
    # "the server treats a repeat with the same local_id as idempotent".
    #
    # Without it: one send, two rows, same local_id and the same
    # client-stamped created_at to the millisecond. Two rows mean two turns,
    # two replies, and whatever was asked for happening twice. Handing back
    # the row we already have is what the client is expecting either way: it
    # upgrades its queued bubble to this id and stops.
    if (already = existing_for_local_id)
      return already
    end

    # A command aimed at Incantation is Incantation's, and nothing else gets first refusal
    # on it — not the stash latch, not the alarm word, not the timer parser, not
    # Familiar. That is what "as if I'd said it out loud" has to mean, or the same
    # words would do two different things depending on which thread they were
    # typed in.
    if for_speak?
      @metadata = @metadata.to_h.merge(kind: :speak)
      message = post!(state: :sent)
      SpeakWorker.perform_async(message.id)
      return message
    end

    # They long-pressed one message and answered THAT. Above everything below
    # it because an explicit target outranks whatever the parsers would make of
    # the same words: "10 more minutes" said at a relayed note is an answer to
    # the person who sent it, not a timer.
    #
    # A reply to a relayed message never reaches Familiar at all - it goes to the
    # person who sent it, which is also why it still works while the provider is
    # down. Everything else is an ordinary turn that happens to name what it's
    # about (Familiar::Oracle::History).
    if familiar? && (target = reply_target)
      @metadata = @metadata.to_h.merge(reply_to: ::Familiar::ThreadReply.quote(target))

      if (route = ::Familiar::ThreadReply.route_for(@user, target))
        message = post!(state: :sent)
        ::Familiar::ThreadReply.send_back!(user: @user, message: message, route: route)
        return message
      end

      # A reply to a Feature Builder's message is that build's to answer, so it
      # goes into the build's session and Familiar is never asked. It carries the
      # build too, so a reply to the reply reaches the same session.
      if (build = ::FeatureBuilder.replied_to(@user, target))
        @metadata = @metadata.to_h.merge(feature_build_id: build.id)
        message = post!(state: :sent)
        ::FeatureBuilder.answer_from_thread!(build, message, target: target)
        return message
      end

      # A feature request's card: the reply builds it, or goes to the build
      # already working on it.
      if (request = ::Familiar::FeatureRequests.replied_to(@user, target))
        message = post!(state: :sent)
        ::Familiar::FeatureRequests.reply!(request, message)
        return message
      end

      # Same for a drafted Arcana change: its card and its questions belong to the
      # session drafting it, which already knows the change.
      if (draft = ::Scribe.replied_to(@user, target))
        @metadata = @metadata.to_h.merge(spell_draft_id: draft.id)
        message = post!(state: :sent)
        ::Scribe.follow_up!(draft, message.body)
        return message
      end
    end

    # Filed by its first word. Above the armed latch so an "Idea:" typed after
    # tapping a bucket still lands in that bucket, without its prefix.
    if familiar? && (filing = self.class.filing(@body))
      kind, words = filing
      return kind == :idea ? file_idea!(words) : file_note!
    end

    # Brain-dump capture: if they armed a "Stash" bucket, THIS message is the
    # idea being dumped, so file it instead of running a normal turn. Their
    # bubble still posts; capture! adds the confirmation.
    if familiar? && (category = ::Familiar::Stash.armed_category(@conversation))
      message = post!(state: :sent)
      return message if ::Familiar::Stash.capture!(@user, @conversation, message, category)

      # It declined - a bare "Thanks!" isn't the thought they armed the latch
      # for. The latch is already cleared, so fall through and answer it like
      # any other message rather than filing it and going quiet.
      dispatch!(message)
      return message
    end

    # Alarm fast path: the word "alarm" on its own and nothing else.
    #
    # Above the timer parser rather than below it, because this one is decided
    # by the whole message being a single known word — there is nothing left to
    # interpret, so it shouldn't be at the mercy of another parser's idea of
    # what that word might be part of.
    #
    # Anything longer still goes to the model: "alarm in 20 minutes" and "alarm
    # at 7" are alarms for LATER, and the one thing this must never do is make a
    # noise in the room in answer to a request to make one at seven o'clock.
    if familiar? && ::Familiar::Alarms.bare_request?(@body)
      message = post!(state: :sent)
      ::Familiar::Alarms.quick_ring!(@user, @conversation)
      return message
    end

    # Timer fast path: "5m", "5m pasta", "timer for 90s". Served straight from
    # Rails, because a model round trip costs several seconds — invisible on a
    # 20-minute timer, most of the countdown on a 10-second one — and is several
    # seconds during which the model might not reach for the talent at all.
    if familiar? && (timer = ::Familiar::Timers.parse_request(@body, conversation: @conversation))
      message = post!(state: :sent)
      ::Familiar::Timers.quick_set!(@user, @conversation, **timer)
      return message
    end

    # SENT, not pending: the server has the message the moment this row exists,
    # and that's the only thing the sender's own bubble is asking about.
    #
    # It used to be created `pending` and flipped to `sent` by TurnDispatcher,
    # which is when the WORKER picks it up. That made the sender's "…" mean "a
    # Sidekiq job hasn't started yet", and it raced: the HTTP response carries
    # this snapshot, the worker's flip goes out over the websocket, and whichever
    # lands second wins. The websocket usually won the race and the stale HTTP
    # echo then repainted the bubble back to pending — where it stayed, because
    # nothing broadcasts that message again. The familiar would be part-way through
    # replying above a message still showing as sending.
    #
    # The two fast paths below already post as `sent` for the same reason. What's
    # still to come is Familiar's turn, and the reply bubble is what says so.
    #
    # Only a spoken message on this path can be taken back (Familiar::Withdrawal):
    # nothing has happened yet, and everything above it already has.
    @metadata = @metadata.to_h.merge(withdrawable: true) if spoken?
    message = post!(state: :sent)
    dispatch!(message)
    message
  end

  private

  def familiar?
    @conversation.familiar?
  end

  def spoken?
    familiar? && @metadata.to_h.stringify_keys["voice"].present?
  end

  # Owner only. Incantation drives the house, the car, the printer and the lists, and
  # a familiar-only household member has no business there — /mode already refuses
  # them a speak thread, and a prefix must not be the way around that.
  #
  # "/j" and "/speak" work from any thread. The bare dot only works in a Familiar
  # one: it was made an Incantation marker for the aside said mid-conversation, and
  # everywhere else it costs more than it buys — a claude, cursor or bash thread
  # is a terminal, where `./bin/setup` and `.env` are what a leading dot means,
  # and sending those to the house was never an aside anyone intended.
  def for_speak?
    return false unless @user.me?
    return true if self.class.speak_command?(@body)

    familiar? && self.class.speak_aside?(@body)
  end

  def reply_target
    return @reply_target if defined?(@reply_target)

    @reply_target = ::Familiar::ThreadReply.target(@conversation, @reply_to)
  end

  # A familiar-only member must never reach the owner's Mac through a
  # claude/bash/speak conversation. Creation and /mode are already locked, so
  # this only fires on an unexpected legacy state.
  def locked_out?
    !@user.me? && !familiar?
  end

  # The row this send already produced, if it produced one. Scoped to the
  # conversation because a local_id is only ever unique within the client that
  # minted it, and matched on the jsonb key the controller writes it under.
  # The same capture the Stash chip arms, so the sorting turn after it is the
  # same one too - including moving a job onto a list or a clock time into a
  # reminder. A bucket armed beforehand still decides where it goes.
  def file_idea!(words)
    category = ::Familiar::Stash.armed_category(@conversation)
    message  = post!(state: :sent)
    return message if ::Familiar::Stash.capture!(@user, @conversation, message, category, body: words)

    dispatch!(message)
    message
  end

  # Written for the nightly audit, not for the companion, so no turn runs.
  def file_note!
    @metadata = @metadata.to_h.merge(kind: ::Familiar::AuditNotes::KIND)
    message = post!(state: :sent)
    ::Familiar::AuditNotes.receipt!(@user, @conversation)
    message
  end

  def existing_for_local_id
    local_id = @metadata.to_h.symbolize_keys[:local_id].to_s
    return nil if local_id.blank?

    @conversation.messages.where("metadata->>'local_id' = ?", local_id).order(:id).first
  end

  def post!(state:)
    message = @conversation.messages.create!(
      user:       @user,
      direction:  :outbound,
      state:      state,
      body:       @body,
      metadata:   @metadata,
      created_at: @created_at,
    )
    attach_files!(message)
    broadcast(message)
    message
  rescue ActiveRecord::RecordNotUnique
    # Two requests carrying one local_id, in flight closely enough that both
    # passed the check at the top of `call`. The unique index is what actually
    # settles it; this hands back the row that won instead of 500ing a send the
    # client is entitled to consider delivered.
    existing_for_local_id or raise
  end

  # Attach the images the client pre-uploaded to /familiar/uploads. They arrive as
  # ActiveStorage signed ids; `find_signed` (not the bang) returns nil for a
  # tampered or expired id, so a bad ref is silently dropped rather than 500ing
  # the send. Attaching before `broadcast` means the very first bubble the
  # client repaints already carries the real attachment.
  def attach_files!(message)
    return if @attachment_signed_ids.empty?

    blobs = @attachment_signed_ids.filter_map { |sid| ActiveStorage::Blob.find_signed(sid) }
    return if blobs.empty?

    message.files.attach(blobs)
    # Say what each picture is OF, behind the turn. The pixels are in front of
    # the model exactly once (Familiar::Oracle::History fades the message to
    # `[image #1234: IMG_4821.jpeg]` afterwards), so without this a photo stops
    # being findable the moment it scrolls past the replay depth - and a
    # filename is not a thing anybody remembers.
    #
    # Here rather than in a model callback: this is the one place a chat photo
    # is attached, so it can't fire for a message with no images and can't race
    # the attach.
    pictures = blobs.reject { |blob| ModelFiles.accepts?(blob.filename.to_s) }
    DescribeImageWorker.enqueue_for(
      user: @user, blobs: pictures, taken_at: message.created_at, message: message,
    )
  end

  def dispatch!(message)
    return if locked_out?

    if @conversation.speak?
      SpeakWorker.perform_async(message.id)
      return
    end

    if familiar? && ::Familiar::SleepGuard.sleeping?(@user)
      # WHY it's asleep decides what happens to this message, and the two
      # answers are opposites.
      #
      # A usage cap has a reset time, so HOLD it: the sleeping chip says what's
      # going on, FamiliarWakeWorker drains the queue in order, and what they typed
      # arrives late rather than never.
      #
      # An outage has no known end, so holding is a promise nobody can keep —
      # the queue might never drain, and meanwhile it looks sent. It FAILS,
      # visibly, with a retry on it (see Familiar::Outage).
      if ::Familiar::Outage.down?
        message.update!(
          state:    :failed,
          metadata: message.metadata.to_h.merge("failure" => ::Familiar::Outage::REASON),
        )
      else
        message.update!(state: :queued)
      end
      broadcast(message.reload)
      return
    end

    ::Familiar::SleepGuard.maybe_wake!(@user) if familiar?

    # Flip the pet to `thinking` the moment a message lands so there's visible
    # life on a normal turn. The reply resolves it back to a mood / neutral.
    ::Familiar::ExpressionState.transition!(@conversation, :turn_started) if familiar?

    # Sidekiq owns the Mac round-trip: inline it held a web-sized AR connection
    # for the whole 5-30s and starved the pool.
    FamiliarDeliverWorker.deliver_after_commit(message.id)
    @turn = true
  end

  def broadcast(message)
    MonitorChannel.broadcast_to(@user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message, message: message.as_wire },
    })
  end
end
