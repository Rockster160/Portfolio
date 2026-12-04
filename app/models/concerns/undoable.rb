# A model whose rows "undo" can put back. Including this and calling
# `undoable` is what puts a model on the allowlist: while an interaction is
# open, every create, update and destroy of one is written down as an effect
# of it, with the columns before and after.
#
# An allowlist on purpose. Anything not on it is kept by an undo, so a row
# that only describes what happened (an execution, a usage row, an error
# report) can never be rolled back by accident.
#
# Captured in after_create/update/destroy rather than after_commit, so the
# effect is written in the same transaction as the change and a rollback takes
# both. `saved_changes` there is exactly this save's.
module Undoable
  extend ActiveSupport::Concern

  # Bookkeeping that changes on every save and is never what anyone meant.
  ALWAYS_IGNORED = %w[created_at updated_at].freeze

  included do
    class_attribute :undo_options, instance_writer: false, default: {}
    # Set on a row an undo is putting back. See #committed!.
    attr_accessor :undo_write

    after_create  { ::Undoable.capture(self, :created) }
    after_update  { ::Undoable.capture(self, :updated) }
    after_destroy { ::Undoable.capture(self, :destroyed) }
  end

  class_methods do
    # `label` names one row the way a reply would ("Shower log"). `only` limits
    # the effect to those columns and to updates alone, for a model where just a
    # couple of columns are the person's (hot links on a User). `ignore` drops
    # columns that move by themselves - usage stamps, job ids - which would
    # otherwise read as "changed since" on every undo. `owns` names the
    # associations whose rows the record draws by itself (a series' dates, an
    # item's reminders): they go with it on an undo instead of blocking it
    # (Undo::Dependents). A lambda narrows one to the rows still its own.
    def undoable(label:, only: nil, ignore: [], owns: [])
      owns = owns.is_a?(Hash) ? owns : owns.index_with { nil }
      self.undo_options = {
        label:  label,
        only:   only&.map(&:to_s),
        ignore: ignore.map(&:to_s),
        owns:   owns.transform_keys(&:to_sym),
      }
    end

    def undo_columns
      return undo_options[:only] if undo_options[:only]

      column_names - ALWAYS_IGNORED - undo_options[:ignore]
    end
  end

  # A row an undo wrote commits whenever the transaction around it does, and
  # a Buddy checklist runs its tools inside one, so the commit can land after
  # the walk has finished. Its commit callbacks (the Jil triggers most models
  # fire from them) keep the bus quiet regardless.
  def committed!(...)
    return super unless undo_write

    ::Undo.reverting { super }
  end

  def self.allowed?(klass)
    klass.is_a?(Class) && klass < ActiveRecord::Base && klass.include?(self) &&
      klass.undo_options[:label].present?
  end

  def self.capture(record, op)
    interaction = ::Interaction.current
    return if interaction.nil? || !allowed?(record.class)
    return if record.class.undo_options[:only] && op != :updated

    before, after = snapshot(record, op)
    return if op == :updated && before.empty?

    interaction.record_effect!(
      kind:   :record,
      target: record,
      op:     op,
      before: before,
      after:  after,
      label:  label_for(record),
    )
  end

  # A destroy keeps the whole row, so it can come back with its own id. A
  # create and an update keep only the columns that count, which is what an
  # undo compares against to tell whether someone touched it since.
  def self.snapshot(record, op)
    columns = record.class.undo_columns
    case op
    when :created then [nil, normalize(record.attributes.slice(*columns))]
    when :destroyed then [normalize(record.attributes), nil]
    else
      changes = record.saved_changes.slice(*columns)
      [normalize(changes.transform_values(&:first)), normalize(changes.transform_values(&:last))]
    end
  end

  # Values as they come back out of jsonb, so a later read of the same row
  # compares equal: times in UTC to the millisecond, symbols as strings. A time
  # written in one zone and read back in another (an undo run from inside a
  # Jil task, which runs in the person's zone) is the same time.
  def self.normalize(values)
    values.transform_values { |value| value.respond_to?(:utc) ? value.utc : value }.as_json
  end

  def self.label_for(record)
    record.class.undo_options[:label].call(record).to_s.squish.presence
  rescue StandardError
    nil
  end

  # The rows a bulk write is about to delete, written down one by one first,
  # since delete_all runs no callbacks of its own.
  def self.capture_delete_all(scope)
    return scope.delete_all if ::Interaction.current.nil?

    scope.find_each { |record| capture(record, :destroyed) }
    scope.delete_all
  end

  # Same for update_all: each row's columns before, and what they become.
  def self.capture_update_all(scope, attrs)
    if ::Interaction.current && allowed?(scope.klass)
      columns = attrs.keys.map(&:to_s) & scope.klass.undo_columns
      scope.find_each { |record|
        before = normalize(record.attributes.slice(*columns))
        after = normalize(attrs.stringify_keys.slice(*columns))
        next if before == after

        ::Interaction.current.record_effect!(
          kind:   :record,
          target: record,
          op:     :updated,
          before: before,
          after:  after,
          label:  label_for(record),
        )
      }
    end
    scope.update_all(attrs)
  end
end
