# == Schema Information
#
# Table name: job_transcripts
#
#  id                 :bigint           not null, primary key
#  announced_at       :datetime
#  cleaned_at         :datetime
#  debrief            :jsonb            not null
#  debriefed_at       :datetime
#  occurred_at        :datetime
#  source             :jsonb            not null
#  speakers           :jsonb            not null
#  tidied_at          :datetime
#  title              :string
#  turns              :jsonb            not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  job_application_id :bigint
#  job_note_id        :bigint
#  user_id            :bigint
#
class JobTranscript < ApplicationRecord
  # UNATTACHED IS A REAL STATE. A recording arrives off the laptop the moment a
  # call ends, and which interview it was is something worked out afterwards
  # from the clock - sometimes with no answer, because the call was not an
  # interview at all. A recording that has not been placed is still a recording;
  # it waits on the interview index to be filed or thrown away.
  belongs_to :job_application, optional: true
  belongs_to :job_note, optional: true
  # Whose it is, on the row, because an unattached one has no application to
  # reach a user through.
  belongs_to :user, optional: true

  # The file as it was dropped in, kept whatever happens to the parse. The
  # turns below are a reading of it and they are edited by hand; the upload is
  # the thing that can be read again if the reading was wrong.
  has_one_attached :file

  validates :turns, presence: true

  before_validation :settle_owner

  scope :ordered, -> { order(Arel.sql("COALESCE(occurred_at, created_at) DESC")) }
  scope :unfiled, -> { where(job_application_id: nil) }

  # What a recorder calls a voice it could not place. Two different people land
  # under it, so it is the one label that must never be treated as a person -
  # `mine?` refuses it even if it somehow got ticked.
  UNKNOWN = TranscriptParser::UNKNOWN

  # Read the file, work out the conversation, and leave the speakers blank for
  # him to name. Nothing guesses who anybody is: the recorder's own guess is
  # `Speaker 2`, and a wrong name on a quote he later reads back is worse than
  # no name at all.
  def ingest!(io, filename: nil)
    text = io.respond_to?(:read) ? io.read : io.to_s
    self.turns = TranscriptParser.call(text)
    self.title = title.presence || File.basename(filename.to_s, ".*").tr("-_", " ").strip.presence
    self.occurred_at ||= job_note&.occurred_at
    self
  end

  # Everybody speaking, in the order they first speak - which is the order the
  # conversation introduces them, and so the order they are easiest to name.
  #
  # Read off `speaker` rather than `raw`, because that is who the turn is ON:
  # a split into sides writes `Me` and `Them` there while `raw` stays the
  # nothing the file said, and a naming form built off `raw` would offer him a
  # row for a label no turn is on any more.
  def labels
    @labels ||= turns.map { |turn| turn["speaker"].presence || turn["raw"].to_s }.compact_blank.uniq
  end

  # Did the file name anybody at all? One label for the whole conversation is
  # the same thing as none: a recorder that heard one voice, or a phone
  # transcription that is half an hour of unbroken text.
  def unlabelled?
    TranscriptParser.speakers_in(turns).size <= 1
  end

  # Whose recording this is. The column is the answer, and an application is
  # the fallback for the rows that predate it - that is where their user lived
  # until the backfill ran, and nothing about reading one should depend on when
  # that happened.
  def owner
    user || job_application&.user
  end

  def filed?
    job_application_id.present?
  end

  # Where the recording came from: the app that was making the noise, and for a
  # browser the site, because the app alone is no use - the same browser carries
  # the interviews and everything else. One of those is the key the skip list
  # matches on, so it is the site first.
  def source_key
    [source["host"], source["bundle"], source["app"]].compact_blank.first
  end

  def source_label
    [source["host"], source["app"]].compact_blank.first
  end

  # Did only one side of it make a sound? His microphone hot with nothing
  # coming back is usually dictation or a room, not a call - though it is also
  # a phone on speaker, which is why it is marked rather than thrown away.
  def one_sided?
    sides = turns.map { |turn| mine?(turn["speaker"].to_s) }.uniq
    sides.size <= 1
  end

  # The opening of it, for recognising which call this was without filing it
  # first. A conversation is recognised from how it STARTS - the introductions
  # and the first question - so it is the top of the recording and not a
  # summary of the middle.
  def opening(count: 6)
    turns.first(count)
  end

  # The pass, while it is on this transcript - the same chip the worker raises,
  # found by the same key. A row here is the one honest answer to "is it
  # actually doing something": the alternative is a column on this table that
  # says a pass started and goes on saying it after the worker that set it
  # died.
  def reading
    @reading ||= BackgroundProcess.live_find(owner, Transcripts::Speakers.key_for(self))
  end

  def reading?
    reading.present?
  end

  # The other pass, on the words rather than on who said them.
  def tidying
    @tidying ||= BackgroundProcess.live_find(owner, Transcripts::Tidy.key_for(self))
  end

  def tidying?
    tidying.present?
  end

  # The third pass, on how the conversation went rather than on what is in it.
  def debriefing
    @debriefing ||= BackgroundProcess.live_find(owner, Transcripts::Debrief.key_for(self))
  end

  def debriefing?
    debriefing.present?
  end

  # The fourth, which runs beside the third: the conversation written out
  # without the noise of speech, so it can be read rather than decoded.
  def cleaning
    @cleaning ||= BackgroundProcess.live_find(owner, Transcripts::Clean.key_for(self))
  end

  def cleaning?
    cleaning.present?
  end

  # Is there a readable version to offer? The stamp rather than the turns,
  # because a conversation that genuinely needed almost nothing doing to it is
  # still one this pass has been over - and the page falls back to the spoken
  # words turn by turn wherever there is no cleaned one.
  def cleaned?
    cleaned_at.present?
  end

  def debriefed?
    debriefed_at.present? && debrief["read"].present?
  end

  # Is anybody marked as him? Nothing can be said about how he did until this
  # is true, because until it is, there is no telling which half of the
  # conversation is his - so it is the one thing the page asks for before it
  # offers to read the recording back to him.
  def placed_me?
    turns.any? { |turn| mine?(turn["speaker"].to_s) }
  end

  # The turn a note in the debrief is about, by the number the page shows -
  # which is the number the note came back carrying, counted from one.
  def said_at(number)
    at = number.to_i - 1
    return nil if at.negative?

    turns[at]
  end

  # A turn the recorder misheard carries `heard` - what it wrote before the
  # words were put right. Counting them is how the page says what a pass
  # actually did: "gone over" and "gone over and found eleven things" are
  # different facts about a recording.
  def mended
    turns.count { |turn| turn["heard"].present? }
  end

  # How many turns read differently once the noise is out. The same fact as
  # `mended` and said the same way: that a recording has been cleaned at all,
  # and whether it needed much doing to it, are two different things a reader
  # wants to know.
  def cleaned
    turns.count { |turn| turn.key?("clean") }
  end

  # How much the read of how it went actually found, counted the way the pass
  # that wrote it counts: the moments, the costs, the things never said and the
  # things to do next. A debrief that read the conversation and had nothing to
  # say about it is a different fact from one with eleven notes in it.
  def noted
    return 0 if debrief["read"].blank?

    [:strongest, :cost, :missed, :next].sum { |key| debrief[key.to_s].to_a.size }
  end

  # Where it is read, absolute, because this is what goes into a message and a
  # push rather than onto a page. An unfiled recording has no page of its own,
  # so it lands on the interview index - which is where it would be filed from.
  def reading_url(**params)
    helpers = Rails.application.routes.url_helpers
    return helpers.loose_transcript_url(id, **params) unless filed?

    helpers.interview_transcript_url(job_application_id, id, **params)
  end

  # The page, or one of the presses on it (`:tidy`, `:debrief`, `:clean`):
  # under its interview once filed, and on its own until then.
  def page_path(action=nil, **params)
    helpers = Rails.application.routes.url_helpers
    return helpers.public_send([action, :loose_transcript_path].compact.join("_"), id, **params) unless filed?

    helpers.public_send(
      [action, :interview_transcript_path].compact.join("_"),
      job_application_id,
      id,
      **params,
    )
  end

  # ONE PLACE DECIDES WHICH WORDS A TURN SHOWS.
  #
  # A cleaned turn is held beside the spoken one rather than over it, so
  # everything that renders a conversation - the page, the JSON the local job
  # hunter reads, a quote in a debrief note - has to choose. Done turn by turn
  # here rather than by swapping the whole list, because the choice is not
  # uniform: a conversation is cleaned in windows, a window the model never
  # answered for has no cleaned version, and the honest thing to show there is
  # what was said.
  #
  # A cleaned turn of "" is a turn that was nothing but noise. It is empty on
  # purpose and the readable version leaves it out, which is why this answers
  # with nil rather than falling back - a fallback would put "Ooh. Um..." back
  # into the one version that exists to not have it.
  def words_of(turn, clean: false)
    return turn["text"].to_s unless clean
    return turn["text"].to_s unless turn.key?("clean")

    said = turn["clean"].to_s
    said.strip.empty? ? nil : said
  end

  # The labels a turn can be moved to. The same list, plus whatever a turn has
  # already been corrected to, so a correction is never the one option missing.
  def speaker_options
    (labels + turns.map { |turn| turn["speaker"].to_s }).reject(&:empty?).uniq
  end

  def name_for(label)
    speakers.dig(label.to_s, "name").presence || label.to_s
  end

  def mine?(label)
    return false if label.to_s == UNKNOWN

    speakers.dig(label.to_s, "me").present?
  end

  # A line of theirs, to tell two unnamed labels apart in the naming form. The
  # first thing somebody says is nearly always the introduction.
  def first_words(label, limit: 90)
    said = turns.find { |turn| turn["speaker"].to_s == label.to_s }
    said.to_h["text"].to_s.truncate(limit)
  end

  def turn_count(label)
    turns.count { |turn| turn["speaker"].to_s == label.to_s }
  end

  # `{ "Speaker 2" => { "name" => "Rocco", "me" => "1" } }` off the form.
  def rename_speakers!(given)
    named = given.to_h.each_with_object({}) { |(label, fields), found|
      name = fields.to_h["name"].to_s.strip
      me = fields.to_h["me"].to_s.present? && fields.to_h["me"].to_s != "0"
      next if name.empty? && !me

      found[label.to_s] = { "name" => name, "me" => me }
    }
    update!(speakers: named)
  end

  # `{ "12" => "Speaker 3" }` - the turns whose speaker he corrected. Only the
  # ones that actually moved are written, so a submit of the whole page does
  # not rewrite 126 rows to say what they already said.
  def reassign!(given)
    moved = turns.dup
    changed = 0
    given.to_h.each do |index, label|
      at = index.to_i
      said = label.to_s
      next if moved[at].nil? || said.empty? || moved[at]["speaker"].to_s == said

      moved[at] = moved[at].merge("speaker" => said)
      changed += 1
    end
    update!(turns: moved) if changed.positive?
    changed
  end

  def spoken_minutes
    first = turns.first.to_h["at"]
    last = turns.last.to_h["to"]
    return nil if first.nil? || last.nil?

    ((last - first) / 60).round
  end

  # Filed onto the interview it was. The recording's own clock stays as it is:
  # it knows when the call actually happened, and the booking only knows when
  # it was meant to.
  def file!(application, note: nil)
    update!(
      job_application: application,
      job_note:        note,
      user:            application.user,
    )
  end

  def label
    title.presence || "Transcript"
  end

  private

  def settle_owner
    self.user ||= job_application&.user
  end
end
