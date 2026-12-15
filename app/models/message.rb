# == Schema Information
#
# Table name: messages
#
#  id              :bigint           not null, primary key
#  body            :text
#  delivered_at    :datetime
#  direction       :integer          default("outbound"), not null
#  external_ref    :string
#  metadata        :jsonb            not null
#  state           :integer          default("pending"), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  user_id         :bigint           not null
#
class Message < ApplicationRecord
  # A message in a familiar conversation.
  # `direction` distinguishes user→server (outbound) from server→user (inbound).
  # `state` covers the lifecycle including :streaming for AI-style
  # progressive-write updates and :delivered for finalised inbound.
  # `metadata` is the open-ended jsonb envelope; `files` carries attachments
  # via ActiveStorage.
  belongs_to :user
  belongs_to :conversation

  # The other threads this same row is shown in. One message, many audiences —
  # see MessageShare for why this isn't a second copy.
  has_many :message_shares, dependent: :destroy
  # NULLIFY, not destroy. A usage row is what a turn COST, and the money is a
  # true fact about the day whichever bubble it was earned on - `familiar:cost`
  # still has to add it up after the message is gone. Without this, deleting any
  # message with spend on it raises a foreign key violation instead, which stops
  # any backfill that deletes messages and is why tearing down an eval
  # conversation used to fail.
  has_many :familiar_usages, dependent: :nullify
  # NULLIFY, same as usages and for a related reason: an Omen is the record
  # that a condition was outstanding, and that stays true after somebody clears
  # the bubble out of the thread. Without this, deleting the message raises a
  # foreign key violation instead — the omen owns a message, but it does not
  # own the thread.
  has_many :omens, dependent: :nullify
  has_many :shared_conversations, through: :message_shares, source: :conversation

  has_many_attached :files

  # Content types accepted for user uploads. Kept deliberately narrow: the
  # familiar's image support is for photos/screenshots the model can actually see, not a
  # general file drop. HEIC/HEIF are accepted at the door because that's what an
  # iPhone hands over out of the Files app, but ImageNormalizer transcodes
  # them to JPEG before storage — no model or non-Safari browser reads HEIC.
  UPLOADABLE_IMAGE_TYPES = (
    ImageNormalizer::PASSTHROUGH_TYPES + ImageNormalizer::TRANSCODE_TYPES
  ).freeze
  MAX_UPLOAD_BYTES = 25.megabytes

  # How long a model-facing image URL stays valid. The fetch (OpenAI pulling an
  # `input_image`, or the Mac downloading before a Claude turn) happens within
  # seconds of the turn dispatching; an hour is slack for a queued Sidekiq job.
  SOURCE_URL_TTL = 1.hour

  enum :direction, { outbound: 0, inbound: 1 }
  # NOTE: never reassign existing integers — enum order is persisted.
  # :queued = held because Familiar is asleep (usage cap). Not yet dispatched;
  # cancellable by the user, drained in order when Familiar wakes.
  enum :state,     { pending: 0, sent: 1, delivered: 2, failed: 3, streaming: 4, queued: 5 }

  scope :recent,        -> { order(created_at: :desc) }
  scope :chronological, -> { order(created_at: :asc) }

  # States where the message has stopped moving. `streaming`, `pending` and
  # `queued` are all mid-flight: a Claude turn re-broadcasts the same row every
  # time its text grows, so anything that counts those counts one reply many
  # times over. `failed` is terminal and does count — it's something to see.
  SETTLED_STATES = %i[sent delivered failed].freeze

  # Receipt chips, notice banners, tapped-action pills and hidden invocation seeds
  # ride the same table as real messages and are not things anyone reads.
  SILENT_KINDS = %w[familiar_activity familiar_notice action_chip familiar_invocation].freeze

  # Rows that exist so something else has an anchor, and are never drawn: a
  # invocation seed the reply hangs on, a quick-action post that gives the Mac
  # somewhere to answer, the `/today` seed. They are real persisted messages, so
  # every reader of the thread has to subtract them, and any reader that forgets
  # renders the house's own scaffolding as a bubble the person appears to have
  # typed.
  scope :not_hidden, -> {
    where("messages.metadata ->> 'hidden' IS DISTINCT FROM 'true'")
  }

  # What counts as something the person still has to look at. ONE definition,
  # shared by the drawer badge, the hamburger badge, the iOS home-screen badge
  # and the push payload's count — four surfaces that would otherwise disagree
  # about the same number. The client mirrors this in
  # `app/javascript/src/pages/familiar/unread.js` for the live path; keep them
  # together.
  scope :readable, -> {
    not_hidden.where(direction: :inbound, state: SETTLED_STATES)
      .where("messages.metadata ->> 'kind' IS NULL OR messages.metadata ->> 'kind' NOT IN (?)", SILENT_KINDS)
  }

  # What the PERSON actually said, and nothing standing in for them. Their own
  # side of the thread carries hidden invocation seeds, receipt chips and tapped
  # action pills alongside what they typed, and every one of those is something
  # the house put there. `readable` is the mirror of this on Familiar's side and
  # uses the same two exclusions.
  scope :spoken, -> {
    not_hidden.where(direction: :outbound)
      .where("messages.metadata ->> 'kind' IS NULL OR messages.metadata ->> 'kind' NOT IN (?)", SILENT_KINDS)
  }

  # Fallback so callers that create messages via `user.messages.create!`
  # (without an explicit conversation) still work — attaches to the user's
  # default conversation. Production callers always pass one explicitly.
  before_validation :assign_default_conversation, on: :create

  after_commit :bump_conversation_activity, on: [:create, :update]

  # `conversation_id` is overridable because a SHARED message is one row shown
  # in two threads (MessageShare), and the client routes every frame by the
  # thread it names. Labelled with its home id, a share would arrive addressed
  # to a conversation the recipient can't see, and be dropped. Default is the
  # home thread, so every existing caller is unaffected.
  def as_wire(conversation_id: self.conversation_id)
    wire = {
      id:              id,
      conversation_id: conversation_id,
      direction:       direction,
      state:           state,
      body:            body,
      external_ref:    external_ref,
      metadata:        metadata,
      attachments:     attachments_wire,
      created_at:      created_at.iso8601(3),
      delivered_at:    delivered_at&.iso8601(3),
    }
    # A production script's card is drawn from the script as it is now.
    if metadata.to_h["kind"] == ProductionScripts::Card::KIND
      wire[:script] = ProductionScripts::Card.wire(self)
    end
    # So is a drafted Arcana change's, from the draft.
    wire[:spell_draft] = Scribe::Card.wire(self) if metadata.to_h["kind"] == Scribe::Card::KIND
    # And a QR label's, with the label drawn as it will print.
    wire[:label_print] = LabelPrinter::Card.wire(self) if LabelPrinter::Card.card?(self)
    wire
  end

  # Image attachments as {filename, content_type, url} for the model paths:
  # Familiar's OpenAI `input_image` blocks (Familiar::Oracle::History) and the Claude
  # handoff (MacAgent.deliver → the Mac). Unlike `attachments_wire`, which
  # emits a same-origin `rails_blob_path` for the PWA to render, these URLs are
  # absolute and directly fetchable by an external service. A blob whose URL
  # can't be built is dropped rather than raising — a broken image must never
  # take down a whole turn (missing over wrong).
  def model_image_sources
    model_images.filter_map { |f|
      url = source_url_for(f)
      next if url.nil?

      { filename: f.filename.to_s, content_type: f.content_type.to_s, url: url }
    }
  end

  # Just the names, for the far end of history where the pixels are no longer
  # worth re-billing (see Familiar::Oracle::History::IMAGE_REPLAY_DEPTH). Skips URL
  # signing entirely.
  def model_image_names
    model_images.map { |f| f.filename.to_s }
  end

  # The same list with the blob each name points at, because the faded marker in
  # Familiar::Oracle::History carries what the picture was OF and that is stored per
  # BLOB (see ImageDescription). Still no URL signing.
  def model_image_refs
    model_images.map { |f| { filename: f.filename.to_s, blob_id: f.blob_id } }
  end

  private

  # Only formats every model reads. Normalization means a fresh upload is always
  # one of these; this guards a legacy row or a Mac-posted file from 400ing an
  # entire turn on a format OpenAI rejects.
  def model_images
    return [] unless files.attached?

    files.select { |f| ImageNormalizer::PASSTHROUGH_TYPES.include?(f.content_type.to_s) }
  end

  def source_url_for(file)
    file.url(expires_in: SOURCE_URL_TTL)
  rescue StandardError => e
    Rails.logger.warn("[Message] image source url failed for blob #{file.blob&.id}: #{e.class}: #{e.message}")
    nil
  end

  def assign_default_conversation
    return if conversation_id.present? || conversation.present?
    return if user.nil?

    self.conversation = Conversation.default_for(user)
  end

  def bump_conversation_activity
    conversation&.touch_activity(created_at)
  end

  def attachments_wire
    return [] unless files.attached?

    described = ImageDescription.where(blob_id: files.map(&:blob_id)).pluck(:blob_id, :body).to_h
    files.map { |f|
      {
        id:           f.id,
        filename:     f.filename.to_s,
        content_type: f.content_type,
        byte_size:    f.byte_size,
        url:          Rails.application.routes.url_helpers.rails_blob_path(f),
        # What the picture is of, for the alt text and for the frame that sits
        # there while the bytes are still coming. The frame already reserves the
        # space; this is what fills it with something worth reading instead of a
        # pulsing rectangle.
        description:  described[f.blob_id],
      }.compact
    }
  end
end
