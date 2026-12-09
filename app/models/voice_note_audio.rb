# == Schema Information
#
# Table name: voice_note_audios
#
#  id                   :bigint           not null, primary key
#  duration             :float            default(0.0), not null
#  piece                :string           not null
#  session              :string           not null
#  side                 :string
#  started_at           :datetime         not null
#  style                :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  byte_conversation_id :bigint
#  user_id              :bigint           not null
#

# The sound of notes taken out loud, a piece at a time, as the phone recorded
# it beside the live transcript. Kept by the session's id rather than the notes
# message: a piece can arrive before the first line has made the notes, or
# after they were summarized, and it belongs to them either way.
#
# The transcript is a reading of this; this is what can be listened to, or
# read again, when the reading was wrong or missed a stretch.
class VoiceNoteAudio < ApplicationRecord
  belongs_to :user
  # The thread the notes were taken in, kept here so notes that never saved a
  # line still have somewhere to land once the Mini has read the recording.
  belongs_to :byte_conversation, optional: true

  has_one_attached :file

  # A call recorded on the Mac comes as two recordings side by side: `me`, the
  # person's own mic, and `them`, what the call played. Everything else (the
  # phone's notes) has no side and is one recording of the room.
  SIDES = [:me, :them].freeze

  validates :session, :piece, :started_at, presence: true
  validates :side, inclusion: { in: SIDES.map(&:to_s) }, allow_nil: true

  scope :ordered, -> { order(:started_at) }

  def self.for_notes(message)
    session = message.metadata.to_h["voice"]
    return none if session.blank?

    where(user_id: message.user_id, session: session).ordered
  end
end
