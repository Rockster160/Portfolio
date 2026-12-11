# Arcana bindings for Anchors - named times that schedules can hang off.
#
# This is the whole point of the anchor system: a new anchor is DATA, not code.
# A spell writes a time under a key, and that key is immediately usable in any
# spell's prophecy as `key-5m`. Nothing in Ruby needs to learn what the key means.
#
#   Anchor.set("sun:sunset", sunset_time, "2026-08-19")
#
# Passing the same identifier again REPLACES that occurrence rather than adding
# another, which is what lets an hourly refresh restate the same days without
# piling up duplicates. Every write re-resolves whatever is scheduled against
# the anchor - see Anchor#propagate!.
class Arcana::Runes::Anchor < Arcana::Runes::Base
  GETTER_ATTRS = [:id, :key, :description].freeze

  def transmute(value)
    case value
    when ::Anchor then value
    when ::Numeric then @casting.user.anchors.find_by(id: value)
    when ::Hash then ::Anchor.for(@casting.user, value[:key])
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::Anchor.for(@casting.user, value)
    end
  end

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    if token_class(line.objname) == :Anchor && GETTER_ATTRS.include?(method_sym)
      return token_val(line.objname)[method_sym]
    end

    fallback(line)
  end

  # Upsert an occurrence, creating the anchor itself the first time. `id` is
  # optional - without it the time is simply appended.
  def set(key, at, id=nil)
    anchor = upsert_anchor(key)
    return nil if anchor.nil?

    time = @casting.transmute(at, :Date)
    return nil if time.blank?

    anchor.set_occurrence(time, identifier: id)
    anchor
  end

  # Drop one occurrence by identifier. The anchor itself stays, so a prophecy
  # pointing at it keeps validating.
  def remove(key, id)
    ::Anchor.for(@casting.user, key)&.remove_occurrence(id).present?
  end

  # Drop every occurrence, keeping the anchor. What a feeder calls when it wants
  # to restate a schedule from scratch rather than upsert into it.
  def clear(key)
    anchor = ::Anchor.for(@casting.user, key)
    return false if anchor.nil?

    anchor.occurrences.destroy_all
    true
  end

  # Forget the anchor entirely. Any prophecy still naming it stops validating, which
  # is the intended loud failure rather than a schedule that quietly never runs.
  def destroy(key)
    ::Anchor.for(@casting.user, key)&.destroy.present?
  end

  # The next time this anchor comes due. Accepts the offset syntax too, so
  # `Anchor.next("sun:sunset-5m")` answers what a prophecy of the same string would.
  def next(expression)
    ::Anchor.resolve(expression, user: @casting.user) ||
      ::Anchor.for(@casting.user, expression)&.next_at(after: ::Time.current)
  end

  def list
    @casting.user.anchors.order(:key).to_a
  end

  # Makes a vow against an anchor. `expression` carries the offset the
  # same way a prophecy does, so `Anchor.vow("sun:sunset-5m", ...)` invokes
  # `scope` five minutes before the next sunset.
  #
  # Bound to the occurrence it resolved to, so if that time later moves the
  # vow moves with it. Keyed by (occurrence, name), so calling this again
  # for the same occurrence updates that row rather than stacking another.
  #
  # Use this for a ONE occurrence at a time job - a pre-event reminder, a
  # leave-by alert. For "every sunset, forever", give a spell the prophecy instead;
  # it re-arms itself and needs no feeder to keep scheduling it.
  def vow(expression, name, scope, data=nil)
    return nil if name.blank? || scope.blank?

    found = ::Anchor.occurrence_for(expression, user: @casting.user)
    return nil if found.nil?

    occurrence, offset = found
    execute_at = occurrence.occurs_at + offset

    # Already gone by - refuse rather than create something that comes due the
    # instant it exists, which reads as "the reminder arrived at the event".
    if execute_at <= ::Time.current
      release(expression, name)
      return nil
    end

    record = @casting.user.vows.where(
      anchor_occurrence_id: occurrence.id, name: name.to_s,
    ).first_or_initialize
    was_new = record.new_record?

    record.update!(
      invoke:         scope.to_s,
      execute_at:     execute_at,
      offset_seconds: offset,
      data:           @casting.transmute(data.presence || {}, :Hash),
      auth_type:      :invoke,
      auth_type_id:   @casting.spell&.id,
      # Un-fired for the same reason Universal#vow_for does it: `ready` is
      # `not_started`, so a spent row re-armed to a future time never comes due.
      started_at:     nil,
      completed_at:   nil,
    )

    ::Arcana::Vows.update(record)
    ::Arcana::Vows.broadcast(record, was_new ? :created : :updated)
    record
  end

  # Tear-down counterpart. Takes the same expression so a rule whose condition
  # stopped holding can release its vow with the string it scheduled with.
  def release(expression, name)
    found = ::Anchor.occurrence_for(expression, user: @casting.user)
    return false if found.nil?

    record = @casting.user.vows.find_by(
      anchor_occurrence_id: found.first.id, name: name.to_s,
    )
    return false if record.nil?

    ::Arcana::Vows.release(record)
    record.destroy.destroyed?
  end

  # Housekeeping a feeder can call after restating its schedule.
  def prune(key)
    ::Anchor.for(@casting.user, key)&.prune!.to_i
  end

  def upsert_anchor(key)
    key = key.to_s.downcase.strip
    return nil if key.blank?

    anchor = @casting.user.anchors.find_or_initialize_by(key: key)
    return anchor if anchor.persisted? || anchor.save

    nil
  end
end
