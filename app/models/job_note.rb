# == Schema Information
#
# Table name: job_notes
#
#  id                 :bigint           not null, primary key
#  body               :text
#  clean_body         :text
#  cleaned_at         :datetime
#  did_well           :integer
#  duration_minutes   :integer
#  follow_up_at       :datetime
#  liked_them         :integer
#  occurred_at        :datetime         not null
#  source             :string
#  spoke_to           :string
#  summary            :string
#  tag                :integer          default("note"), not null
#  url                :string
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  agenda_item_id     :bigint
#  job_application_id :bigint           not null
#
class JobNote < ApplicationRecord
  belongs_to :job_application
  has_many :transcripts, class_name: "JobTranscript", dependent: :nullify

  # The beats of an application. `note` is the default and carries no meaning
  # beyond "this happened"; the rest read as a status in the timeline, and
  # three of them decide the job is over (see `implied_status`).
  #
  # Numbered in the order they were added, never in reading order — the integer
  # is what's in the column. TAG_LABELS below is the order a person sees.
  enum :tag, {
    note:           0,
    applied:        1,
    heard_back:     2,
    recruiter_call: 3,
    interview:      4,
    take_home:      5,
    offer:          6,
    rejected:       7,
    withdrew:       8,
    responded:      9,
    scheduled:      10,
    acknowledged:   11,
    availability:   12,
    cancelled:      13,
    reminder:       14,
    reached_out:    15,
    ignored:        16,
  }

  # Reading order, and the order of the dropdown. `responded` is the other half
  # of `heard_back`: they wrote, then you wrote back. Which of those two a
  # timeline ends on is the whole question of whether the ball is in your court.
  #
  # `scheduled` sits above `interview` because that's the order they happen in:
  # one books it, the other is it having happened. `availability` sits directly
  # above `scheduled` for the opposite reason - the two are the pair most easily
  # confused, and adjacency in the dropdown is how a person tells them apart.
  #
  # An ask for times is NOT a booking. It is the one beat on this list waiting
  # on HIM: "send me your availability" is a task, and tagging it `scheduled`
  # both says an interview exists that doesn't and offers to put it on the
  # calendar as a timed event.
  #
  # `cancelled` is `scheduled` undone. It closes the booking cluster rather than
  # splitting it: scheduled-then-interview is the order those two happen in and
  # nothing goes between them, so the cancellation sits at the end of the three
  # beats it belongs with. A booked phone screen was called off by the organiser -
  # METHOD:CANCEL on the same UID - and there was no value on this list for it.
  # `withdrew` is THEM pulling out, `rejected` settles the whole application, and
  # neither had happened. So the beat was filed as `scheduled` a second time,
  # which is the tag that BOOKS a meeting: the card offered to put the cancelled
  # interview back on the calendar, and the calendar row from the first booking
  # sat there until it was read out in a briefing a day later.
  #
  # It does NOT settle the application - see IMPLIED_STATUS. A round falling
  # through is not the process ending, and at KODE Health the rejection that did
  # end it arrived four hours afterwards as its own beat.
  #
  # `reached_out` is THEM opening it: a recruiter or a hiring manager who came
  # to him first, where `applied` would be him going to them. It is the first
  # beat on a row he never applied to, and it is a person on their side moving,
  # so it is a rung and an interaction like `heard_back` - and his move next.
  #
  # `reminder` is a machine nudging about something already on the timeline -
  # DocuSign re-sending the onboarding packet every day until it is signed, a
  # screening vendor saying the form is still outstanding. It needed a tag of
  # its own because it kept wearing the tag of the thing it reminds about: one
  # offer re-sent four times read as four offers. It is not an interaction - it
  # moves no rung, starts no round, doesn't make a quiet row look active, and
  # is never the latest beat when asking whose move it is (see NOT_INTERACTIONS).
  #
  # `acknowledged` is the ATS auto-reply, and it needed a tag of its own because
  # neither neighbour is honest about it. `applied` is a thing THEY did, and
  # stamping it on a machine's receipt says they applied twice; `heard_back` is
  # a person writing, which is the beat actually being waited on, and a robot
  # wearing it makes a live application look answered.
  #
  # `ignored` is him declining to engage at all, and it is the answer to a
  # `reached_out` row: a recruiter came to him about something he does not want,
  # so there is no reply to write and nothing to chase. Without it the row sat
  # on the waiting strip asking him to answer a message he had decided not to
  # answer, and the only ways out claimed something untrue - `withdrew` is THEM
  # pulling out, `rejected` says they said no.
  #
  # The last three are out of the chronology on purpose: they are housekeeping
  # rather than beats in a process, and `note` led the list only because it is
  # the default a blank form wants - which is now said where that form is built
  # rather than by sitting a tag out of order.
  TAG_LABELS = {
    "reached_out"    => "Reached out",
    "applied"        => "Applied",
    "acknowledged"   => "Acknowledged",
    "heard_back"     => "Heard back",
    "responded"      => "Response",
    "recruiter_call" => "Recruiter call",
    "availability"   => "Availability",
    "scheduled"      => "Scheduled",
    "interview"      => "Interview",
    "cancelled"      => "Cancelled",
    "take_home"      => "Take-home",
    "offer"          => "Offer",
    "rejected"       => "Rejected",
    "withdrew"       => "Withdrew",
    "ignored"        => "Ignored",
    "note"           => "Note",
    "reminder"       => "Reminder",
  }.freeze

  # WHO CAUSED IT, printed beside the label in the dropdown.
  #
  # Half this list is a pair: the same moment seen from his side and theirs, or
  # from a person's and a robot's. The names alone do not separate them -
  # "Applied" and "Acknowledged" are both true of the day he applied - and the
  # wrong half of a pair is the failure that keeps happening: `applied` on an
  # ATS receipt says they applied twice, `heard_back` on a robot makes a live
  # application look answered.
  TAG_ORIGINS = {
    "reached_out"    => "them",
    "applied"        => "you",
    "acknowledged"   => "a machine",
    "heard_back"     => "them",
    "responded"      => "you",
    "recruiter_call" => "a meeting",
    "availability"   => "them",
    "scheduled"      => "them",
    "interview"      => "a meeting",
    "cancelled"      => "them",
    "take_home"      => "them",
    "offer"          => "them",
    "rejected"       => "them",
    "withdrew"       => "them",
    "ignored"        => "you",
    "note"           => "you",
    "reminder"       => "a machine",
  }.freeze

  # What the Type dropdown offers. The origin rides along in the option text and
  # NOT in `tag_label`, which is what the timeline chips print - a chip saying
  # "Heard back — them" is a label explaining itself to somebody who is not
  # choosing anything.
  def self.tag_options
    TAG_LABELS.map { |tag, label| ["#{label} — #{TAG_ORIGINS[tag]}", tag] }
  end

  # Beats that are on the timeline without anything having happened. See
  # `reminder` above.
  NOT_INTERACTIONS = %w[reminder].freeze

  # The beats that mean HIS MOVE, and what each one is asking for. A timeline
  # ending on one of these is an application waiting on him rather than on them,
  # which is the difference between a board you read and a board you work from.
  #
  # `heard_back` and `responded` are the pair that makes the rule legible: they
  # wrote, then you wrote back. Ending on the first is your move; ending on the
  # second is theirs. `scheduled` is deliberately out - turning up is not a task,
  # and the booking already has the loudest strip on the page. So are
  # `cancelled` (they rebook) and `recruiter_call`/`interview` (they decide).
  BALL_IN_COURT = {
    "availability" => "Send availability",
    "take_home"    => "Take-home to do",
    "offer"        => "Answer the offer",
    "heard_back"   => "Reply to them",
    "reached_out"  => "Reply to them",
  }.freeze

  # HOW FAR a process actually got, for the handful of applications where one
  # started. Only beats a person on THEIR side can cause are on this ladder:
  # `applied` is his own move and `acknowledged` is a machine's receipt, and
  # between them they are nine tenths of every row on the board - most
  # applications are never answered by anybody. `responded` is his move too,
  # and a nudge into silence is not interest. `rejected` and `withdrew` settle
  # the row, so an application carrying one has already stopped being live.
  #
  # `cancelled` shares `scheduled`'s rung. A round falling through does not
  # un-reach the rung it fell from, and they rebook from exactly there.
  #
  # The one judgment call is a take-home under an interview, on the grounds
  # that it is usually the gate BEFORE the people. A company that uses one as
  # its first filter leaves that row reading a rung shallow, which is cheaper
  # than the reverse - an application that has only been set homework should
  # not outrank one that has been in the room.
  ENGAGEMENT_DEPTH = {
    "heard_back"     => 1,
    "reached_out"    => 1,
    "availability"   => 2,
    "scheduled"      => 3,
    "cancelled"      => 3,
    "recruiter_call" => 4,
    "take_home"      => 5,
    "interview"      => 6,
    "offer"          => 7,
  }.freeze

  # What a rung is called: the tag's own label, since that is the vocabulary
  # already on the dropdown, the chips and the timeline. The column is headed
  # "Stage" and the rung is the FURTHEST one reached, so `cancelled` reads as
  # the "Scheduled" it shares a rung with - the booking happened, and what
  # became of it is on the timeline rather than in a one-word column.
  DEPTH_LABELS = {
    1 => "Heard back",
    2 => "Availability",
    3 => "Scheduled",
    4 => "Recruiter call",
    5 => "Take-home",
    6 => "Interview",
    7 => "Offer",
  }.freeze

  # A tag that settles the whole application, not just this moment in it.
  # Logging the rejection IS marking the job rejected — having to then go and
  # change a dropdown saying the same thing is how a tracker goes stale.
  IMPLIED_STATUS = {
    "offer"    => :offer,
    "rejected" => :rejected,
    "withdrew" => :closed,
    "ignored"  => :ignored,
  }.freeze

  MAX_BODY = 10_000

  # The one line the timeline shows while the beat is collapsed. Short enough to
  # read at a glance and long enough to carry what a mail actually said; past
  # this it is the body again, and the body is one click away.
  MAX_SUMMARY = 300

  # HOW IT WENT, AND HOW THEY WERE. Two numbers rather than one, because they
  # come apart constantly: a screen he fumbled with somebody he would happily
  # work for, and a polished hour with a company he came away cold on. Averaged
  # into one figure they cancel out and the row reads as a 5 either way.
  #
  # 0-10 rather than 1-5, in his words, and the ends mean something: 0 is "that
  # was a disaster" / "I would not take this job", 10 is "could not have gone
  # better" / "I want to work here". A rating is never required and nil is NOT
  # zero - see the migration.
  SENTIMENT_FLOOR = 0
  SENTIMENT_CEILING = 10

  # The notch below the scale, which the slider sits on until he moves it.
  #
  # A range input always submits a value - left alone it posts its midpoint - so
  # a plain 0-10 slider would stamp a 5 on an interview beat whose BODY was
  # being corrected. The form's bottom notch is this, and `clear_unrated` turns
  # it back into nil on the way in, which is what keeps a question he never
  # answered out of the average. Never stored.
  SENTIMENT_UNRATED = -1

  # The questions, in the order they are asked. `did_well` first because it is
  # the one he will have an answer to the moment the call ends.
  SENTIMENT = {
    did_well:   "How well did I do?",
    liked_them: "How much did I like them?",
  }.freeze

  # THE BEATS WORTH RATING: the ones where he was in the room. A mail has no
  # opinion in it, and offering a slider under an ATS receipt is how a timeline
  # fills up with numbers that mean nothing. `interview` and `recruiter_call`
  # are the two tags that say a conversation happened.
  CONVERSATIONS = %w[recruiter_call interview].freeze

  # An event needs a length before the calendar will take it. `duration_minutes`
  # is the answer whenever it was given; this is the slot to book when it
  # wasn't, and it's editable on the agenda like any other event.
  DEFAULT_INTERVIEW_MINUTES = 60

  # Where follow-ups and interviews go. A person-facing calendar name, so it's a
  # string, and it's a preference rather than a requirement — an account without
  # one falls back through the agenda default to the oldest writable calendar.
  FOLLOW_UP_AGENDA_NAME = "Tasks".freeze

  # How long a booking stays correctable by a second one. See `withdraw_booking`
  # - long enough for the retraction to arrive overnight, short enough that a
  # second round booked later in the week is its own meeting rather than a
  # correction of the first.
  BOOKING_CORRECTION_WINDOW = 1.day

  before_validation :normalize_fields
  before_validation :clear_unrated
  before_validation :settle_applied_before_receipt, on: :create
  # `after_save`, not `after_create`: a note usually becomes a receipt by being
  # RETAGGED, not by being created as one — Familiar::JobMailOffer files arriving
  # mail as a plain `note` and Familiar::Talents add_job_note revises it in place.
  # Gated on the two columns the callback reads so an unrelated touch is free.
  after_save :settle_receipt_after_applied,
    if: -> { acknowledged? && (saved_change_to_tag? || saved_change_to_occurred_at?) }
  # Asking for times again withdraws the booking those times were for, and so
  # does a corrected booking landing behind the first one - and so, most plainly
  # of all, does the organiser calling it off.
  #
  # And so does the application ENDING. A rejection leaves no future interview
  # standing, which is not a reading of the mail - it is what `rejected` means,
  # and `IMPLIED_STATUS` already settles the row on it. That was the beat which
  # actually turned up at KODE Health: the phone screen was cancelled at 12:13pm
  # and the rejection landed at 4:14pm, and because this list held only the three
  # booking tags, a rejected application kept a Friday interview on the calendar
  # and read it out on four consecutive mornings. `withdrew` is the same fact
  # from the other side.
  #
  # `withdraw_booking` needs nothing for it: the `BOOKING_CORRECTION_WINDOW`
  # narrowing is `if scheduled?` only, so a rejection correctly reaches every
  # future booking on the row rather than just the recent ones.
  #
  # `after_commit`, because retiring the other note's calendar row runs that
  # note's own callbacks.
  after_commit :withdraw_booking, on: [:create, :update],
    if: -> {
      (availability? || scheduled? || cancelled? || rejected? || withdrew?) &&
        previous_changes.key?("tag")
    }

  # An untagged note IS its words, so it needs some. Every other tag already
  # says what happened — "logged an interview on the 14th" is a whole fact —
  # and demanding a sentence beside it is what produced notes reading "Applied."
  # underneath a chip reading APPLIED.
  validates :body, presence: true, if: :note?
  validates :body, length: { maximum: MAX_BODY }
  validates :clean_body, length: { maximum: MAX_BODY }
  validates :occurred_at, presence: true
  validates :source, :spoke_to, length: { maximum: 120 }
  validates :summary, length: { maximum: MAX_SUMMARY }
  validates :url, length: { maximum: 2_000 }
  validates :duration_minutes,
    numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 24 * 60 },
    allow_nil:    true
  validates :did_well, :liked_them,
    numericality: {
      only_integer:             true,
      greater_than_or_equal_to: SENTIMENT_FLOOR,
      less_than_or_equal_to:    SENTIMENT_CEILING,
    },
    allow_nil:    true

  # Oldest first — the order it happened in, which is what everything that
  # reasons about a timeline wants.
  scope :ordered, -> { order(occurred_at: :asc, id: :asc) }

  # Newest first, for reading. `reorder` because the association already carries
  # `ordered`, and appending to it would leave the ascending sort in front and
  # this one doing nothing.
  scope :recent, -> { reorder(occurred_at: :desc, id: :desc) }

  # Everything this person still owes someone, soonest first. Deliberately has
  # no floor: a follow-up you missed last Tuesday is MORE outstanding than one
  # due on Friday, and dropping it off the bottom of the list is how a chase
  # gets forgotten. It leaves on its own when the application does — the merge
  # below takes it out the moment the job stops being live.
  scope :follow_ups_for, ->(user) {
    scope = joins(:job_application).where(job_applications: { user_id: user.id })
    scope = scope.merge(JobApplication.live)
    scope.where.not(follow_up_at: nil).order(:follow_up_at)
  }

  # The LAST beat on an application, one row per application. A timeline is read
  # from the end: what has to happen next is a question about the most recent
  # thing that happened, and an older note of the same tag is history.
  # Reminders are skipped: a nudge about the offer is not the last thing that
  # happened, the offer is.
  scope :latest_per_application, -> {
    where(
      "job_notes.id = (" \
      "SELECT inner_notes.id FROM job_notes inner_notes " \
      "WHERE inner_notes.job_application_id = job_notes.job_application_id " \
      "AND inner_notes.tag <> #{tags[:reminder]} " \
      "ORDER BY inner_notes.occurred_at DESC, inner_notes.id DESC LIMIT 1)",
    )
  }

  # Where the BALL IS. `follow_ups_for` answers a different question - it reads
  # `follow_up_at`, so it only ever sees a beat somebody put a date on, and
  # three of the four tags that mean "your move" routinely arrive without one.
  # An availability request is the clearest: it is a task with no deadline
  # attached, so it showed up in neither strip and sat on the board as an
  # ordinary note between two things the company did.
  #
  # Longest-waiting first. A request from nine days ago is more overdue than
  # this morning's, and sorting by date descending buries exactly the one that
  # has been ignored.
  scope :waiting_on_you_for, ->(user) {
    scope = joins(:job_application).where(job_applications: { user_id: user.id })
    scope = scope.merge(JobApplication.live).where(tag: BALL_IN_COURT.keys)
    scope.latest_per_application.reorder(occurred_at: :asc, id: :asc)
  }

  # Any beat that says a person on their side moved. Used to pick the few
  # applications actually in play out of the wall.
  scope :engaged, -> { where(tag: ENGAGEMENT_DEPTH.keys) }

  # Every beat that means somebody on their side ANSWERED. The engagement
  # ladder is the one a live process climbs, and it leaves the two settling
  # tags off because a row carrying either has stopped being live - but a no is
  # still a reply, and `withdrew` is them pulling out. For the question of
  # whether anybody ever answered at all, both count.
  #
  # What is left over is the whole of a quiet application: his own `applied`
  # and `responded`, the ATS receipt, and the plain notes a timeline collects.
  ANSWERED_TAGS = (ENGAGEMENT_DEPTH.keys + %w[rejected withdrew]).freeze

  scope :answered, -> { where(tag: ANSWERED_TAGS) }

  # Owed now: due today in THEIR day, or already missed.
  #
  # The zone is the whole of it. There is no `config.time_zone`, so a bare
  # `Time.current.end_of_day` is midnight UTC - which is 6pm in MDT, and from
  # 6pm onward a follow-up due later the same evening read as "still ahead" and
  # dropped off the count somebody is working from. Nothing announced that; the
  # number just went down for the rest of the evening and came back overnight.
  # Same trap Lore#waiting_label documents, in the same direction.
  #
  # The user is a required argument rather than a defaulted zone because the
  # only way to get this right is to know whose day is being asked about, and a
  # default would quietly be UTC again.
  scope :due_now, ->(user, at=Time.current) {
    zone = ::ActiveSupport::TimeZone[user&.timezone.to_s] || ::Time.zone
    where(follow_up_at: ..at.in_time_zone(zone).end_of_day)
  }

  # Declared ABOVE `sync_follow_up` because after_commit callbacks run in
  # reverse order here (load_defaults 7.0): the venue goes on the row that
  # `sync_follow_up` has just written.
  after_commit :place_interview_venue, on: [:create, :update]
  after_commit :sync_follow_up, on: [:create, :update]
  after_commit :retire_follow_up, on: :destroy
  after_commit :sync_job_waiting
  after_commit :settle_application
  after_commit :refresh_fitness, on: :create
  after_commit :announce_application, on: [:create, :update],
    if: -> { applied? && saved_change_to_tag? }
  # ON CREATE ONLY, and never again by itself. A second pass overwrites a
  # version he has edited, and the whole point of the readable one being a
  # column rather than a render is that his edits to it stick - so re-cleaning
  # is a press and not a consequence of saving the beat.
  #
  # `clean_body` already set means it arrived with one: a beat filed by a
  # script that wrote both halves is not waiting to be read by anything.
  after_commit :clean_up, on: :create, if: -> { cleanable? && clean_body.blank? }

  def tag_label
    TAG_LABELS[tag] || "Note"
  end

  # THE ONE LINE, so the timeline can be a timeline.
  #
  # Every beat now keeps the whole message, which is the right thing to keep and
  # the wrong thing to print: twelve mails at full length is not a history of an
  # application, it is a mailbox. So the row shows this and the message sits
  # behind the arrow.
  #
  # `summary` first, because the model writes one for every mail it files and
  # that is a sentence about what the mail SAYS. Failing that, the first line of
  # the body that is not a greeting - which for a mail is reliably the ask, and
  # for something he typed is the line he led with. Failing even that, the tag,
  # because "Applied" under a chip reading APPLIED is still better than a blank
  # row.
  GREETING = /\A(hi|hey|hello|dear|greetings|good (morning|afternoon|evening))\b[^\n]{0,40}\z/i

  def headline
    summary.presence || opening_line || tag_label
  end

  # Is the whole of it already on the row? A one-line note is its own summary,
  # and an arrow that opens to show the same sentence again is a control that
  # does nothing.
  def more_to_read?
    return true if cleaned?

    said = body.to_s.strip
    return false if said.empty?

    said != headline
  end

  # A conversation he was part of, and so a beat he can rate. The tag is the
  # whole test - see CONVERSATIONS.
  def conversation?
    CONVERSATIONS.include?(tag.to_s)
  end

  def cleaned?
    clean_body.present?
  end

  # ONE PLACE DECIDES WHICH WORDS A BEAT SHOWS, the same way `words_of` does it
  # for a turn of a recording.
  #
  # The readable version is held BESIDE what he typed rather than over it, so
  # every surface - the page, the brief written before an interview, anything
  # quoting a beat later - has to choose. The readable one is the default
  # wherever the question is what was said, because that is what it exists for;
  # what he typed is one tap away and it is the version that survives a
  # cleaning that went wrong.
  def reading(clean: true)
    return body.to_s unless clean
    return body.to_s unless cleaned?

    clean_body.to_s
  end

  # Worth offering the press? Only on a beat he was in the room for and typed
  # himself. A mail is already prose and cleaning one is a call spent making an
  # ATS receipt read more nicely.
  def cleanable?
    conversation? && body.to_s.strip.length >= Notes::Clean::LEAST_WORTH_IT
  end

  def rated?
    SENTIMENT.keys.any? { |field| self[field].present? }
  end

  # The pair, as `{did_well: 8, liked_them: 6}`, with the ones he never answered
  # left out rather than zeroed.
  def sentiment
    SENTIMENT.keys.index_with { |field| self[field] }.compact
  end

  # One number for the row, and it is the mean of the answers he GAVE. Rating
  # only half of them is an ordinary thing to do - "that went well" is known
  # immediately, "do I want to work here" sometimes takes a day - and reading
  # the blank as a nil would hide the half he did answer.
  def sentiment_average
    given = sentiment.values
    return nil if given.empty?

    (given.sum.to_f / given.size).round(1)
  end

  # What this beat is asking HIM for, or nil when the next move is theirs. One
  # table for the strip at the top of the board and for the row on the calendar,
  # which were two half-answers: `follow_up_attrs` named the availability case
  # and called the other three "Follow up", which says nothing about what is
  # owed when what is owed is a take-home.
  def owed
    BALL_IN_COURT[tag.to_s]
  end

  # "45m", "1h 15m". Nil when nobody said, which is most of them.
  def duration_label
    return nil if duration_minutes.blank?
    return "#{duration_minutes}m" if duration_minutes < 60

    hours, mins = duration_minutes.divmod(60)
    mins.zero? ? "#{hours}h" : "#{hours}h #{mins}m"
  end

  # The calendar row this note's follow-up put on the agenda, if it's still
  # there. Someone deleting it from the agenda is allowed to — a stale id here
  # simply reads as "no follow-up on the calendar" and re-creates on next save.
  #
  # A row somebody else sent belongs to whoever sent it: its notes field is the
  # invite's description, which goes back out to the organizer and the other
  # attendees, and an inbound sync overwrites it anyway. So this returns only a
  # row this note may WRITE to, which also keeps `retire_follow_up` from
  # deleting a booking the note merely adopted.
  #
  # `InterviewLink.official?` rather than `external_uid` alone, because an
  # external_uid is Google's and an invite that arrived as mail never gets one -
  # it is keyed on `metadata.invite.uid` instead. Read the narrow way, a mail
  # invite the note had adopted was a row this method called its own, and the
  # first save with no follow-up time on it would have destroyed the company's
  # own booking.
  def follow_up_item
    return nil if agenda_item_id.blank?

    item = AgendaItem.find_by(id: agenda_item_id)
    return nil if item.nil? || ::InterviewLink.official?(item)

    item
  end

  private

  def normalize_fields
    self.occurred_at ||= Time.current
    self.body     = tidy_body
    self.source   = source.to_s.strip.presence
    self.url      = url.to_s.strip.presence
    self.spoke_to = spoke_to.to_s.strip.presence
  end

  # The slider's bottom notch means UNRATED, and this is where it stops being a
  # number - see SENTIMENT_UNRATED. Anything below the scale is the same answer,
  # so the test is the floor rather than that one value: a browser clamping to
  # its own minimum must not land on a score.
  def clear_unrated
    SENTIMENT.each_key do |field|
      given = self[field]
      self[field] = nil if given.present? && given < SENTIMENT_FLOOR
    end
  end

  # THE SUBMISSION HAPPENED BEFORE THE RECEIPT FOR IT. ALWAYS.
  #
  # `applied` is stamped when he says he sent it, and saying so is a thing he
  # gets to at his own pace - after the tab has loaded, after he has read the
  # confirmation page, sometimes minutes later. The ATS auto-reply is sent by a
  # machine the moment the form lands. So the receipt regularly arrives on the
  # board FIRST, and the timeline reads as though he applied in response to
  # being thanked for applying.
  #
  # Four rows were already like that: Fieldwire by twelve minutes, Instrumentl by
  # seven seconds, JPMorganChase by twenty-five, Epicor by five and a half
  # minutes. The gap is noise in every case - what it is measuring is how long
  # he took to press a button, not anything about the application.
  #
  # So the `applied` beat is moved to just before the earliest receipt, and only
  # ever BACKWARDS. A submission genuinely made after an acknowledgement is not
  # a thing that happens; a submission recorded after one is routine.
  #
  # Only on create, and only against `acknowledged`: a later `heard_back` or
  # `rejected` says nothing about when the form was sent, and rewriting history
  # off those would be inventing rather than correcting.
  #
  # BOTH ORDERS OF WRITING, because either note can be the second one. This
  # first shipped handling only an `applied` written after its receipt, and
  # University of Utah went out of order two hours later: jobhunt wrote
  # `applied` at 5:31:32pm, and the receipt card tapped at 5:44pm stamped the
  # mail's own 5:31:30pm. That is the COMMON order - jobhunt records the
  # submission the moment it happens, and the receipt waits on a tap. Three of
  # the five that were out of order were written that way round.
  def settle_applied_before_receipt
    return unless tag.to_s == "applied"
    return if job_application.nil? || occurred_at.nil?

    receipt = job_application.notes.where(tag: :acknowledged).minimum(:occurred_at)
    return if receipt.nil? || occurred_at < receipt

    self.occurred_at = receipt - 1.second
  end

  # The same rule from the receipt's side: the submissions already on the row
  # that now sit at or after it. `update_all` for the reason the backfill gives
  # - the only change is a clock correction, and `sync_follow_up` and
  # `refresh_fitness` have nothing to answer about one.
  def settle_receipt_after_applied
    receipt = job_application.notes.where(tag: :acknowledged).minimum(:occurred_at)
    late    = job_application.notes.where(tag: :applied, occurred_at: receipt..)
    return if late.update_all(occurred_at: receipt - 1.second, updated_at: Time.current).zero?

    job_application.touch_activity!
  end

  # A company that asks for availability has cancelled whatever was booked - and a
  # `cancelled` note says so outright, which is the case this was missing.
  #
  # The two notes are different rows: the mail saying "she can no longer meet on
  # the 24th, send more times" lands as its own `availability` note, while the
  # booking lives on the earlier `scheduled` one that holds the agenda item. So
  # retagging the arrival leaves a meeting nobody is going to sitting on the
  # calendar, and nothing in the path that files the mail ever looks at the
  # other row.
  #
  # Clearing `follow_up_at` is the whole of it: `sync_follow_up` on that note
  # sees a blank and retires its agenda item. The note itself stays - it is
  # still the record that an interview was booked - and only the date it is
  # waiting on goes, which is the thing that stopped being true.
  #
  # FUTURE ONLY. An interview that already happened is history, and an
  # availability request weeks later is about the next round rather than a
  # withdrawal of that one.
  #
  # A second BOOKING supersedes the first the same way, and that half has its
  # own limit. "Please disregard the last email, here is the correct time"
  # arrived three minutes behind the confirmation it replaced and both notes
  # kept their dates, so the board went on calling the withdrawn one the next
  # interview - the calendar row was cleared by hand and the note holding it
  # was not. But two rounds genuinely booked a week apart are also two future
  # `scheduled` notes, and cancelling the earlier one there would take a real
  # meeting off the calendar silently. BOOKING_CORRECTION_WINDOW is what
  # separates them: a correction lands while the first one is still news.
  #
  # ONLY BACKWARDS, and that is the `occurred_at` bound rather than the
  # `created_at` one. A booking made after this note's moment is the ANSWER to
  # it, not a casualty of it: Neighbor sent a booking link at 10:38 and he
  # picked Thursday 11am off it at 12:28, so retagging the 10:38 arrival to
  # `availability` - which is what it always was - reached forwards and took
  # Thursday off the calendar. Every backdated repair has the same shape, and so
  # does a watcher that delivers two mails out of order.
  def withdraw_booking
    return if job_application.nil?

    booked = job_application.notes.where(tag: :scheduled).where(follow_up_at: Time.current..)
    booked = booked.where.not(id: id).where(occurred_at: ..occurred_at)
    booked = superseded_bookings(booked) if scheduled?
    booked.find_each { |note| note.update(follow_up_at: nil) }
    answered_chases.find_each { |note| note.update(follow_up_at: nil) } if scheduled?
  end

  # The "Send availability" tasks a booking answers. Times were asked for, a
  # time got booked, so the chase is done; left alone it sits on the calendar
  # beside the interview it led to. Same bounds as the bookings above: only
  # chases still in the future, and only ones that came before this booking.
  def answered_chases
    chases = job_application.notes.where(tag: :availability).where(follow_up_at: Time.current..)
    chases.where.not(id: id).where(occurred_at: ..occurred_at)
  end

  # Which of the other future bookings this one REPLACES, as opposed to joins.
  #
  # Two ways to be a replacement, and the window was only ever the first of
  # them. The second is the shape iCapital arrived in: they moved the interview
  # UP, from Friday the 16th to Wednesday the 14th, and a booking that lands
  # earlier than one already standing cannot be the round after it. The window
  # missed it because the note it replaced was two days old, so the board and
  # three mornings of briefings carried both as separate interviews.
  #
  # The trade this makes, stated because it is the one the window exists to
  # avoid: an application that genuinely books a later round first and an
  # earlier one second loses the later row's follow-up. The note and its body
  # stay; it is the calendar item that goes. Against a stale interview being
  # read out as the next one, which has now happened, that is the cheaper way
  # to be wrong - and an interview process books one round at a time.
  def superseded_bookings(booked)
    fresh = booked.where(created_at: BOOKING_CORRECTION_WINDOW.ago..)
    return fresh if follow_up_at.blank?

    fresh.or(booked.where(follow_up_at: follow_up_at..))
  end

  # The first line that says something, for a beat nothing wrote a summary for.
  #
  # A greeting is the first line about as often as not, and `Hi Rocco,` on the
  # timeline is worth less than the date already beside it - so the search
  # starts below it. Capped at the summary length, because that is the space
  # this is standing in for.
  def opening_line
    said = body.to_s.split("\n").map(&:strip).reject(&:empty?)
    found = said.find { |line| !line.match?(GREETING) }
    found.presence&.truncate(MAX_SUMMARY)
  end

  # Blank lines off the top and bottom, and nothing else. `strip` was doing this
  # job and taking the FIRST line's indentation with it, so a block pasted in
  # already indented came out with line one flush and the rest hanging — ragged
  # in exactly the case the indentation was there to serve.
  #
  # CRLF is normalised because pasted email arrives full of it, and a stray \r
  # is one more invisible character to reason about later.
  def tidy_body
    text = body.to_s.gsub(/\r\n?/, "\n")
    text = text.sub(/\A(?:[ \t]*\n)+/, "")
    text.sub(/\s+\z/, "").presence
  end

  # A follow-up isn't a second reminder system — it's an agenda task, so the
  # notification settings, the day view and the familiar's briefing all pick it up
  # without knowing this feature exists.
  def sync_follow_up
    return retire_follow_up if follow_up_at.blank?

    item = follow_up_item
    return write_follow_up_item if item.nil?

    item.update(follow_up_attrs)
    item.agenda.broadcast!
  end

  # Any note can be the one carrying the office address, so every landing
  # re-reads the application's onsite bookings. See InterviewVenue.
  def place_interview_venue
    ::InterviewVenue.place!(job_application)
  end

  def clean_up
    ::NoteCleanWorker.perform_async(id)
  end

  def write_follow_up_item
    adopted = adopt_official_invite
    return adopted if adopted

    agenda = follow_up_agenda
    return if agenda.nil?

    item = agenda.agenda_items.create(follow_up_attrs.merge(status: :confirmed))
    return unless item.persisted?

    update_columns(agenda_item_id: item.id, updated_at: Time.current)
    agenda.broadcast!
  end

  # ONE ROW FOR ONE INTERVIEW, where the company has already put it there.
  #
  # The internal twin existed because the invite could not be written on: its
  # notes are the event description and go back out to the organizer and every
  # other attendee. `InterviewLink` moved the pointer to `metadata`, which
  # nothing sends outward - so the invite can now carry the one thing this row
  # was created to carry, and a second row beside it only shows up twice in the
  # day view and the briefing.
  #
  # Nothing is written to the invite but that pointer. Its notes, its name and
  # its time stay the organizer's.
  #
  # Only the booking itself. A chase task is a different thing to do at a
  # different time and never adopts anything.
  def adopt_official_invite
    return nil unless scheduled? && follow_up_at.present?

    item = ::InterviewLink.official_twin(job_application, follow_up_at)
    return nil if item.nil?
    return item if agenda_item_id == item.id

    ::InterviewLink.stamp!(item, job_application)
    update_columns(agenda_item_id: item.id, updated_at: Time.current)
    item.agenda.broadcast!
    item
  end

  def retire_follow_up
    item = follow_up_item
    return if item.nil?

    agenda = item.agenda
    item.destroy
    update_columns(agenda_item_id: nil, updated_at: Time.current) if persisted?
    agenda.broadcast!
  end

  # The row this puts on the agenda. The date means two different things
  # depending on the tag above it: on a `scheduled` note it IS the interview, so
  # it goes on as a timed event where an appointment belongs; on everything else
  # it's a chase you owe them, which is a task.
  #
  # Both shapes are spelled out in full — including `end_at: nil` for a task —
  # so that re-tagging a note converts the item it already wrote instead of
  # leaving an event wearing half of a task's fields.
  def follow_up_attrs
    minutes = duration_minutes || DEFAULT_INTERVIEW_MINUTES
    # What the row on the agenda is FOR. "Follow up: ApartmentIQ" against an ask
    # for times says nothing about what is owed; the whole point of the tag is
    # that there is a specific thing to do.
    prefix  = (scheduled? ? "Interview" : owed.presence || "Follow up")

    {
      name:     "#{prefix}: #{job_application.company}",
      kind:     scheduled? ? :event : :task,
      start_at: follow_up_at,
      end_at:   (follow_up_at + minutes.minutes if scheduled?),
      notes:    item_notes,
      color:    job_application.color,
    }
  end

  # The link to JOIN first where the beat names one, then the link to the
  # application's own page, then whatever the beat said. The row on the calendar
  # is what gets read on the day - and from a notification in the morning there
  # is no board in front of you to find the company on.
  #
  # A calendar invitation is mostly boilerplate - the organiser, the guest list,
  # the forwarding notice - and the one line worth having two minutes beforehand
  # sits ten lines down inside it. Lifting it out is what makes the row usable
  # from a notification rather than only readable.
  #
  # ALL OF IT. The column is `text` and the beat is usually a confirmation mail,
  # where the half past 500 characters is the half that says who is joining the
  # call and what it is about. Everything that SHOWS this already clamps for its
  # own space - 40 characters in an event search result, 60 in the familiar's context -
  # so the truncation here bought nothing and cost the only full copy the
  # calendar row had. The brief written off this row then reported the ellipsis
  # as a fact about the interview.
  def item_notes
    link = ::MeetingLink.in(body)
    join = ("Join: #{link}" if link.present?)
    [join, job_application.interview_url, body.to_s.strip.presence].compact.join("\n\n")
  end

  # Somewhere local and writable. A Google-managed calendar is deliberately
  # skipped: a follow-up is a task and Google only takes events, and even the
  # interview — which IS an event — would have to be written to Google first
  # and mirrored back rather than created here.
  #
  # A calendar called "Tasks" wins outright, ahead of the general default: this
  # code is naming a destination, and the preference is for when nobody does.
  # Matched loosely because a calendar name is typed by a person — one on this
  # account ends in a space.
  def follow_up_agenda
    agendas = job_application.user.editable_agendas.where(source: :user).order(:id).to_a
    return nil if agendas.empty?

    named = agendas.find { |a| a.name.to_s.strip.casecmp?(FOLLOW_UP_AGENDA_NAME) }
    return named if named

    preferred = AgendaPreference.for(job_application.user).default_agenda_id
    agendas.find { |a| a.id == preferred.to_i } || agendas.first
  end

  # Only the newest note gets to speak for the application. Back-filling an
  # interview from three weeks ago shouldn't reopen a job that was rejected
  # since, and typing up an old rejection shouldn't close a live one.
  def settle_application
    implied = IMPLIED_STATUS[tag]
    return if implied.nil?
    return if destroyed?
    return unless newest_note?
    return if job_application.status.to_s == implied.to_s

    job_application.update(status: implied)
  end

  # Whether this application is waiting on HIM is a property of its LAST beat,
  # so the only things that can change it are a beat landing, being retagged and
  # being deleted - which is this callback, on all three.
  def sync_job_waiting
    ::Familiar::JobWaiting.sync!(job_application_id)
  end

  # The dashboard's daily rows are PUSHED. The Fitness cell refreshes itself
  # only at midnight, and the one thing that rebroadcasts it is an ActionEvent
  # landing — so the applications row, which is neither, says so itself or
  # sits a day stale on a wall somebody is reading to decide whether they are
  # done for the day.
  # Invokes `job_application:action:applied` so a spell can count the
  # submission (the Apply to Jobs chore). Once per application: a second
  # `applied` beat on the same row, a receipt filed as one, is the same
  # submission. Only when the beat is dated today in the owner's zone, so
  # back-filling last month's applications counts nothing.
  def announce_application
    user = job_application&.user
    return if user.nil?

    others = JobNote.where(job_application_id: job_application_id, tag: :applied).where.not(id: id)
    return if others.exists?
    return unless user.timezone { occurred_at.to_date == Time.current.to_date }

    payload = {
      action:      :applied,
      id:          job_application_id,
      company:     job_application.company,
      role:        job_application.role,
      source:      source,
      occurred_at: occurred_at.iso8601,
    }
    ::Arcana.invoke(user, :job_application, payload, auth: :invoke)
  end

  def refresh_fitness
    return unless applied?
    return unless job_application.user&.me?

    ::FitnessBroadcast.broadcast
  end

  def newest_note?
    job_application.notes.maximum(:occurred_at).to_i <= occurred_at.to_i
  end
end
