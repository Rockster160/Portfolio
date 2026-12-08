# == Schema Information
#
# Table name: recording_transcripts
#
#  id                   :bigint           not null, primary key
#  error                :string
#  finished_at          :datetime
#  kind                 :integer          default("notes"), not null
#  relayed_at           :datetime
#  result               :jsonb            not null
#  session              :string
#  started_at           :datetime
#  status               :integer          default("waiting"), not null
#  style                :string
#  title                :string
#  version              :integer          default(1), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  byte_conversation_id :bigint
#  job_application_id   :bigint
#  job_note_id          :bigint
#  job_transcript_id    :bigint
#  user_id              :bigint           not null
#

# A recording on its way to becoming a transcript, made on the Mac Mini
# (~/code/Byte/transcriber) and posted back here.
#
# Rails never listens to the audio. It keeps the files, hands the Mini signed
# links to them (`relay_payload`), and takes what comes back. The Mini hears the
# whole recording at once, so who said what is worked out across all of it, and
# "Speaker 2" is the same voice from start to finish.
#
# Two kinds:
#
#   notes   the one-minute pieces the phone records while notes are taken out
#           loud (VoiceNoteAudio), joined by their session. This is what's left
#           when the live transcript lost something, so it's asked for whatever
#           the live lines look like.
#   upload  a recording dropped on an interview, attached here.
#
# A newer request supersedes an older one: every request bumps `version`, and
# only an answer for the current version is kept. A piece arriving after the
# notes ended asks again with everything, so a transcript is never missing the
# end of what was said.
class RecordingTranscript < ApplicationRecord
  belongs_to :user
  belongs_to :byte_conversation, optional: true
  belongs_to :job_application, optional: true
  belongs_to :job_transcript, optional: true
  # The beat an uploaded recording was handed over against.
  belongs_to :job_note, optional: true

  # An uploaded recording. Notes keep their audio on VoiceNoteAudio.
  has_one_attached :file

  enum :kind, { notes: 0, upload: 1 }
  enum :status, { waiting: 0, done: 1, failed: 2 }, default: :waiting

  # Long enough for a job that waited on a Mini that was off for the night.
  URL_TTL = 12.hours

  # Asked again on every boot of the Mini until done; past this it's let go.
  WAITING_FOR = 7.days

  scope :still_waiting, -> { waiting.where(updated_at: WAITING_FOR.ago..) }

  # Asks for the transcript of a notes session, or asks again with whatever
  # has arrived since. Nil when the phone recorded nothing for it: notes
  # taken in a browser have no audio.
  def self.request_for_session!(user:, session:)
    return nil if session.blank?

    pieces = VoiceNoteAudio.where(user: user, session: session.to_s)
    return nil unless pieces.exists?

    notes = Buddy::VoiceNotes.latest_for(user, session)
    record = (
      begin
        find_or_create_by!(user: user, session: session.to_s) { |made| made.kind = :notes }
      rescue ActiveRecord::RecordNotUnique
        find_by!(user: user, session: session.to_s)
      end
    )
    latest = pieces.order(:started_at).last
    record.update!(
      style:             record.style || notes&.metadata&.dig("style") || latest.style,
      byte_conversation: record.byte_conversation || notes&.byte_conversation ||
        latest.byte_conversation,
    )
    record.request!
  end

  # Whether a piece arriving now should ask again: once the notes have asked
  # for a transcript, anything later belongs in it.
  def self.requested_for?(user, session)
    session.present? && exists?(user: user, session: session.to_s)
  end

  # Sends it to the Mini, superseding anything already on its way.
  def request!
    with_lock {
      bump = persisted? && (relayed_at.present? || !waiting?)
      update!(
        status:     :waiting,
        version:    bump ? version + 1 : version,
        relayed_at: nil,
        error:      nil,
      )
    }
    RecordingTranscriptRelayWorker.perform_async(id, version)
    self
  end

  # What the Mini is handed: every file, with where it starts on the
  # recording's clock. Links expire; the Mini asks for a fresh payload on boot.
  def relay_payload
    { id: id, version: version, audio: audio }
  end

  def audio
    return [{ url: file.url(expires_in: URL_TTL), offset: 0 }] if upload?

    pieces = audio_pieces.to_a
    zero = pieces.first&.started_at
    pieces.map { |piece|
      { url: piece.file.url(expires_in: URL_TTL), offset: (piece.started_at - zero).round(3) }
    }
  end

  def audio_pieces
    VoiceNoteAudio.where(user: user, session: session).ordered.with_attached_file
  end

  # The Mini's answer. Stale answers (an older version) are dropped, and a
  # fresh one is handed on to whatever asked for it.
  def receive!(version:, result:)
    kept = with_lock {
      next false unless version.to_i == self.version && waiting?

      update!(
        status:      :done,
        result:      clean(result),
        started_at:  clock_zero,
        finished_at: Time.current,
        error:       nil,
      )
    }
    deliver if kept
    kept
  end

  def fail!(version:, error:)
    with_lock {
      next false unless version.to_i == self.version && waiting?

      update!(status: :failed, error: error.to_s.truncate(500), finished_at: Time.current)
    }
  end

  # The turns, in order: { speaker: 1, start: 0.4, end: 3.1, text: "..." }.
  def segments
    Array(result["segments"]).map(&:symbolize_keys)
  end

  def words
    segments.sum { |segment| segment[:text].to_s.split.length }
  end

  # When a segment was said, on the wall clock.
  def said_at(segment)
    started_at + segment[:start].to_f
  end

  private

  def deliver
    case kind.to_sym
    when :notes then Buddy::VoiceNotes::Recording.apply!(self)
    when :upload then Transcripts::FromRecording.call(self)
    end
  end

  # The first piece of notes is the recording's zero; an upload starts when the
  # conversation it records did, if that's known.
  def clock_zero
    return started_at || created_at if upload?

    audio_pieces.first&.started_at || created_at
  end

  def clean(result)
    given = result.respond_to?(:to_unsafe_h) ? result.to_unsafe_h : result.to_h
    segments = Array(given["segments"] || given[:segments]).filter_map { |segment|
      segment = segment.to_h.stringify_keys
      text = segment["text"].to_s.squish
      next if text.empty?

      {
        "speaker" => segment["speaker"].to_i,
        "start"   => segment["start"].to_f,
        "end"     => segment["end"].to_f,
        "text"    => text,
      }
    }
    {
      "duration" => (given["duration"] || given[:duration]).to_f,
      "speakers" => (given["speakers"] || given[:speakers]).to_i,
      "segments" => segments,
    }
  end
end
