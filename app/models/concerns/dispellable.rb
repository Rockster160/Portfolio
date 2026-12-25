# A model whose rows a dispel can put back. Including this and calling
# `dispellable` is what puts a model on the allowlist: while an interaction is
# open, every create, update and destroy of one is written down as an effect
# of it, with the columns before and after.
#
# An allowlist on purpose. Anything not on it is kept by a dispel, so a row
# that only describes what happened (a cast log, a usage row, an error
# report) can never be rolled back by accident.
#
# Captured in after_create/update/destroy rather than after_commit, so the
# effect is written in the same transaction as the change and a rollback takes
# both. `saved_changes` there is exactly this save's.
module Dispellable
  extend ActiveSupport::Concern

  # Bookkeeping that changes on every save and is never what anyone meant.
  ALWAYS_IGNORED = %w[created_at updated_at].freeze

  included do
    class_attribute :dispel_options, instance_writer: false, default: {}
    # Set on a row a dispel is putting back. See #committed!.
    attr_accessor :dispel_write

    after_create  { ::Dispellable.capture(self, :created) }
    after_update  { ::Dispellable.capture(self, :updated) }
    after_destroy { ::Dispellable.capture(self, :destroyed) }
  end

  class_methods do
    # `label` names one row the way a reply would ("Shower log"). `only` limits
    # the effect to those columns and to updates alone, for a model where just a
    # couple of columns are the person's (hot links on a User). `ignore` drops
    # columns that move by themselves - usage stamps, job ids - which would
    # otherwise read as "changed since" on every dispel. `owns` names the
    # associations whose rows the record draws by itself (a series' dates, an
    # item's reminders): they go with it on a dispel instead of blocking it
    # (Dispel::Dependents). A lambda narrows one to the rows still its own.
    # `skip` names rows the app makes for itself the first time something needs
    # them, which a dispel of whatever needed them first must keep.
    def dispellable(label:, only: nil, ignore: [], owns: [], skip: nil)
      owns = owns.is_a?(Hash) ? owns : owns.index_with { nil }
      self.dispel_options = {
        label:  label,
        only:   only&.map(&:to_s),
        ignore: ignore.map(&:to_s),
        owns:   owns.transform_keys(&:to_sym),
        skip:   skip,
      }
    end

    def dispel_columns
      return dispel_options[:only] if dispel_options[:only]

      column_names - ALWAYS_IGNORED - dispel_options[:ignore]
    end
  end

  # A row a dispel wrote commits whenever the transaction around it does, and
  # a familiar checklist runs its talents inside one, so the commit can land after
  # the walk has finished. Its commit callbacks (the invocations most models
  # fire from them) keep the bus quiet regardless.
  def committed!(...)
    return super unless dispel_write

    ::Dispel.reverting { super }
  end

  def self.allowed?(klass)
    klass.is_a?(Class) && klass < ActiveRecord::Base && klass.include?(self) &&
      klass.dispel_options[:label].present?
  end

  def self.capture(record, op)
    interaction = ::Interaction.current
    return if interaction.nil? || !allowed?(record.class)
    return if record.class.dispel_options[:only] && op != :updated
    return if record.class.dispel_options[:skip]&.call(record)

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
  # dispel compares against to tell whether someone touched it since.
  def self.snapshot(record, op)
    columns = record.class.dispel_columns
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
  # written in one zone and read back in another (a dispel run from inside a
  # Spell, which runs in the person's zone) is the same time.
  def self.normalize(values)
    values.transform_values { |value| value.respond_to?(:utc) ? value.utc : value }.as_json
  end

  def self.label_for(record)
    record.class.dispel_options[:label].call(record).to_s.squish.presence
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
      columns = attrs.keys.map(&:to_s) & scope.klass.dispel_columns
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
