# == Schema Information
#
# Table name: familiar_usages
#
#  id                  :bigint           not null, primary key
#  cached_input_tokens :integer          default(0), not null
#  cost_micros         :bigint           default(0), not null
#  env                 :integer          default("production"), not null
#  input_tokens        :integer          default(0), not null
#  kind                :integer          default("turn"), not null
#  model               :string           not null
#  origin_uid          :string
#  output_tokens       :integer          default(0), not null
#  reasoning_tokens    :integer          default(0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  conversation_id     :bigint
#  message_id          :bigint
#  user_id             :bigint           not null
#
class FamiliarUsage < ApplicationRecord
  # One model API call: what it consumed and what it cost.
  #
  # A single Familiar turn writes several of these when it round-trips through
  # get_context, so per-message cost is a SUM over message_id rather than a
  # single row. Compaction writes a row with no message attached.
  belongs_to :user
  belongs_to :conversation, optional: true
  belongs_to :message, optional: true

  # NOTE: never reassign existing integers — enum order is persisted.
  #
  # `eval` is the familiar:eval harness. It bills exactly like a turn, so it
  # has to be recorded, but it must stay separable: a few eval runs can dwarf a
  # day of real use, and folding them into the same total would make the
  # projected bill meaningless.
  # `idea_note` is Familiar::IdeaDwell settling a stretch of conversation onto the
  # idea it was about. It bills like a compaction and is just as invisible, but
  # it's the one kind nobody asked for per-turn, so it stays separable.
  # `compile` is Familiar::Compile — the background pass that reads a finished
  # stretch and writes lore and follow-ups off it. Its own kind rather than
  # folded into `idea_note`, so the first time either number looks wrong it's
  # possible to tell which one moved.
  # `image_describe` is Familiar::ImageDescriber writing what a picture is of, once,
  # when it arrives. Separable because it is the only one that scales with
  # PHOTOS rather than with turns: a day of sending twenty pictures and barely
  # talking looks nothing like a day of talking, and folded in it would read as
  # a conversation that cost a fortune.
  # `job_triage` is Emails::JobTriage deciding whether one inbound email is a
  # beat in the job search. Separable because it scales with the INBOX rather
  # than with anything anyone did: a week of heavy spam and no conversation at
  # all still bills, and folded in it would read as turns nobody took.
  # `announce` is Familiar::Announce writing a message the app asked to pass on.
  # `branch_name` is FeatureBuilder::BranchName naming a build's branch, once,
  # when the build starts.
  # `build_title` is FeatureBuilder::Title naming a build, once, when it starts.
  # `amazon_names` is AmazonFriendlyName naming the products on a delivery, once
  # per product.
  # `arcana` is an Oracle.ask from a spell, made through OracleRequest on the key the
  # spell names. That key is usually the account owner's, but it is whoever's
  # secret it is, so it bills to them rather than to the shared total.
  # `image_generate` is Familiar::ImageGenerator drawing a picture someone asked
  # for. Separable because one picture costs as much as dozens of turns, and
  # folded in it would read as a conversation that suddenly got expensive.
  # `voice_notes` is Familiar::VoiceNotes summarizing notes taken out loud, once,
  # when the session ends. Scales with how long they talked, not with turns.
  # `voice_transcribe` is a voice hot link's recording turned into words on
  # the server, a stretch at a time.
  enum :kind, {
    turn:             0,
    compaction:       1,
    eval:             2,
    idea_note:        3,
    compile:          4,
    image_describe:   5,
    job_triage:       6,
    sentiment:        7,
    announce:         8,
    arcana:           9,
    branch_name:      10,
    amazon_names:     11,
    build_title:      12,
    image_generate:   13,
    build_repo:       14,
    voice_notes:      15,
    voice_transcribe: 16,
  }

  # Where the call was made. Prod only ever saw its own rows until local spend
  # started syncing in, and without this the bill reads as if the laptop were
  # free. Crossed with `kind` it says which of the three local things it was:
  # an eval sweep (development + eval), poking the familiar on localhost (development +
  # anything else), or the spec suite (test).
  #
  # `test` rows are fabricated — the fake client invents its token counts — so
  # they are recorded for completeness and excluded from spend.
  enum :env, { production: 0, development: 1, test: 2 }, prefix: :from

  # `origin_uid` is set only on rows that arrived from somewhere else. It names
  # the machine and the row that spent the money, and it is what the prod copy
  # dedupes on, so re-sending a spool file is harmless.
  # The dashboard's month bar. A turn writes several rows in a few seconds and
  # an eval sync lands hundreds at once, so the first row claims the next
  # minute and one refresh covers everything written in it.
  REFRESH_EVERY = 1.minute
  after_create_commit :schedule_spend_refresh, if: -> { Rails.env.production? }

    scope :billed, -> { where.not(env: :test) }
  scope :synced,   -> { where.not(origin_uid: nil) }
  scope :unsynced, -> { where(origin_uid: nil) }

  scope :chronological, -> { order(created_at: :asc) }
  scope :since,         ->(time) { where(created_at: time...) }
  scope :between,       ->(from, to) { where(created_at: from...to) }

  # Record one call. Takes the client's result hash directly so callers don't
  # have to know the usage field names or the cost math.
  #
  # Returns nil when the call reported no usage (a rejected request bills
  # nothing, so there is nothing to record).
  def self.record!(result, user:, kind: :turn, conversation: nil, message: nil)
    usage = result[:usage]
    return nil if usage.blank?

    model = result[:model].to_s
    create!(
      user:                user,
      conversation:        conversation,
      message:             message,
      kind:                kind,
      model:               model,
      input_tokens:        usage[:input_tokens].to_i,
      cached_input_tokens: usage[:cached_input_tokens].to_i,
      output_tokens:       usage[:output_tokens].to_i,
      reasoning_tokens:    usage[:reasoning_tokens].to_i,
      cost_micros:         Familiar::Oracle::Pricing.cost_micros(usage, model: model),
      env:                 Rails.env,
    ).tap { |row| Familiar::UsageSpool.append!(row) }
  end

  def schedule_spend_refresh
    return unless Rails.cache.write(:gpt_spend_refresh, true, expires_in: REFRESH_EVERY, unless_exist: true)

    SpendingRefreshWorker.perform_in(REFRESH_EVERY)
  end

    # Total spend for a scope, in micro-dollars.
  def self.spend_micros
    sum(:cost_micros)
  end

  # Per-message rollup, the shape mirrored onto Message#metadata["usage"] so
  # the client can render a cost without joining.
  def self.rollup_for_message(message)
    rows = where(message_id: message.id)
    return nil if rows.empty?

    {
      "calls"               => rows.count,
      "model"               => rows.first.model,
      "input_tokens"        => rows.sum(:input_tokens),
      "cached_input_tokens" => rows.sum(:cached_input_tokens),
      "output_tokens"       => rows.sum(:output_tokens),
      "cost_micros"         => rows.sum(:cost_micros),
    }
  end

  # The portion of input that hit the prompt cache. Familiar's system prompt and
  # tool schemas are a stable ~23k-token prefix, so a healthy number here is
  # high — a persistently low one means the prefix is being invalidated and the
  # turn is costing ~10x more input than it needs to.
  def cache_hit_rate
    return 0.0 if input_tokens.zero?

    cached_input_tokens / input_tokens.to_f
  end

  def cost_usd
    cost_micros / Familiar::Oracle::Pricing::MICROS_PER_DOLLAR.to_f
  end

  def to_s
    "#{kind} #{model} in=#{input_tokens}(#{cached_input_tokens} cached) " \
      "out=#{output_tokens} #{Familiar::Oracle::Pricing.format_micros(cost_micros)}"
  end
end
