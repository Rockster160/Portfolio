# == Schema Information
#
# Table name: interactions
#
#  id           :bigint           not null, primary key
#  dispelled_at :datetime
#  kind         :integer          not null
#  label        :text
#  source       :integer          not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  dispel_id    :bigint
#  parent_id    :bigint
#  reverts_id   :bigint
#  user_id      :bigint           not null
#
# One thing that happened: a person saying something, pressing something,
# the familiar acting on their behalf, or the background doing its own work. Every
# Arcana cast log and every recorded change hangs off one, which is what lets
# a dispel find the last thing a person did and walk back everything it set off.
#
# The interaction open on this thread lives in `Interaction.current`. Entry
# points open one, anything nested inside joins it, and Sidekiq carries it into
# immediate jobs (lib/sidekiq_interaction_middleware.rb). It is only written to
# the database once something needs its id - a cast log, an effect, a job -
# so a request that changed nothing leaves no row.
class Interaction < ApplicationRecord
  KEY = :current_interaction
  # How long an effect can be dispelled, and how long effects are kept for it.
  EFFECTS_KEPT_FOR = 7.days

  belongs_to :user
  belongs_to :parent, class_name: "Interaction", optional: true
  belongs_to :reverts, class_name: "Interaction", optional: true
  # The dispel holding this one dispelled right now. A recast clears it.
  belongs_to :dispelled_by,
    class_name:  "Interaction",
    foreign_key: :dispel_id,
    optional:    true,
    inverse_of:  false
  has_many :children,
    class_name:  "Interaction",
    foreign_key: :parent_id,
    inverse_of:  :parent,
    dependent:   :nullify
  has_many :effects, class_name: "InteractionEffect", dependent: :delete_all
  # A run outlives what set it off: usage and billing count every one.
  has_many :cast_logs, dependent: :nullify

  enum :source, {
    words:    0,
    app:      1,
    hot_link: 2,
    shortcut: 3,
    familiar: 4,
    hearth:   5,
    prophecy: 6,
    timer:    7,
    agenda:   8,
    webhook:  9,
    link:     10,
    dispel:   11,
  }, prefix: :from

  # `direct` is a person doing something, and the only kind a dispel ever picks.
  # `dispel` is a revert, and a recast is a dispel of one.
  enum :kind, { direct: 0, indirect: 1, dispel: 2 }

  DIRECT_SOURCES = [:words, :app, :hot_link, :shortcut, :familiar, :hearth].freeze

  scope :recent, -> { order(created_at: :desc, id: :desc) }
  scope :not_dispelled, -> { where(dispelled_at: nil) }
  scope :dispellable_window, -> { where(created_at: EFFECTS_KEPT_FOR.ago..) }

  # A pending parent is only written when this one is, so a chain of entry
  # points that changed nothing writes nothing.
  attr_accessor :pending_parent

  class << self
    def current
      Thread.current[KEY]
    end

    # The id of the open interaction, writing it first if it hasn't been.
    def current_id
      current&.persist!&.id
    end

    # Joins the interaction already open, or opens one when none is. What an
    # entry point calls: the outermost one decides the source, and a label is
    # only filled in where the outer one had none.
    def open(user, source:, label: nil, &)
      if current
        current.describe(label)
        return yield(current)
      end
      return yield(nil) unless user.is_a?(::User) && user.persisted?

      run(build_for(user, source, label), &)
    end

    # Always a new interaction, nested under the one open (or `parent`). For a
    # unit that has to stand on its own inside another: each familiar talent call,
    # each scheduled fire, a dispel.
    def start(user, source:, label: nil, kind: nil, parent: current, &)
      return yield(nil) unless user.is_a?(::User) && user.persisted?

      interaction = build_for(user, source, label, kind: kind)
      interaction.parent = parent if parent&.persisted?
      interaction.pending_parent = parent if parent&.new_record?
      run(interaction, &)
    end

    # Runs inside an interaction that is already written - a Sidekiq job
    # carrying the one that enqueued it, an immediate vow firing.
    def resume(id, &)
      interaction = find_by(id: id) if id.present?
      return yield(current) if interaction.nil?

      run(interaction, &)
    end

    # Runs with nothing open, for a loop that serves many interactions and
    # belongs to none of them.
    def detached(&)
      run(nil, &)
    end

    def kind_for(source)
      return :dispel if source.to_sym == :dispel

      DIRECT_SOURCES.include?(source.to_sym) ? :direct : :indirect
    end

    # Where an Arcana cast came from, for one that runs with nothing open.
    def source_for_auth(auth)
      case auth&.to_sym
      when :prophecy then :prophecy
      when :agenda then :agenda
      when :link then :link
      when :words then :words
      when :familiar then :familiar
      when :cast, :userpass, :jwt then :app
      else :webhook
      end
    end

    private

    def build_for(user, source, label, kind: nil)
      new(
        user:       user,
        source:     source,
        kind:       kind || kind_for(source),
        label:      label.to_s.squish.truncate(200).presence,
        created_at: Time.current,
      )
    end

    def run(interaction)
      previous = Thread.current[KEY]
      Thread.current[KEY] = interaction
      yield(interaction)
    ensure
      Thread.current[KEY] = previous
    end
  end

  # Written on first need. A row saved inside a transaction that rolls back is
  # new again afterwards (Rails restores the state), so the next need writes
  # it again rather than pointing at a row that isn't there.
  def persist!
    return self if persisted?

    self.parent ||= pending_parent&.persist!
    save!
    prune_effects if direct?
    self
  rescue StandardError => e
    Rails.logger.warn("[Interaction] couldn't record #{source}: #{e.class}: #{e.message}")
    nil
  end

  # `target` is a record, or `target_type`/`target_id` name something outside
  # the database (a HASS entity, the car). Recording must never be the reason
  # the change itself fails, so this logs and moves on.
  def record_effect!(
    kind:,
    op:,
    target: nil,
    target_type: nil,
    target_id: nil,
    before: nil,
    after: nil,
    label: nil)
    return if persist!.nil?

    # Not through `effects`: a row rolled back with its transaction stays in
    # that association, and the next save of this interaction would write it
    # again.
    InteractionEffect.create!(
      interaction_id: id,
      kind:           kind,
      op:             op,
      target_type:    target ? target.class.name : target_type.to_s,
      target_id:      target ? target.id.to_s : target_id&.to_s,
      before:         before,
      after:          after,
      label:          label.to_s.squish.truncate(200).presence,
      created_at:     Time.current,
    )
  rescue StandardError => e
    what = target_type || target&.class
    Rails.logger.warn("[Interaction] couldn't record #{op} on #{what}: #{e.message}")
    nil
  end

  def describe(text)
    text = text.to_s.squish.truncate(200).presence
    return if text.nil? || label.present?

    persisted? ? update_column(:label, text) : self.label = text
  end

  # What a person would call it. An app press has no words of its own, so it
  # is named by the first thing it changed, or the first thing it led to (a
  # message is named by the familiar call it set off).
  def title
    label.presence || effects.min_by(&:id)&.title || children.first&.title ||
      source.to_s.tr("_", " ")
  end

  def dispelled?
    dispelled_at.present?
  end

  # What the activity page offers a dispel on: the same rule the finder uses.
  def dispellable?
    direct? && !dispelled? && created_at > EFFECTS_KEPT_FOR.ago && effects.any?
  end

  # Holds something a dispel would put back, not only things it can just name
  # as gone for good (a text, a print).
  def reversible?
    persisted? && effects.where.not(kind: :one_way).exists?
  end

  private

  def prune_effects
    stale = InteractionEffect.where(created_at: ...EFFECTS_KEPT_FOR.ago).limit(500)
    InteractionEffect.where(id: stale.select(:id)).delete_all
  end
end
