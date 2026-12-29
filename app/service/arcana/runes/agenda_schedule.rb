class Arcana::Runes::AgendaSchedule < Arcana::Runes::Base
  PERMIT_ATTRS = [:name, :notes, :location, :arrive_early_minutes, :travel_by, :color, :metadata].freeze
  GETTER_ATTRS = [
    :id, :kind, :starts_on, :until_on, *PERMIT_ATTRS
  ].freeze

  def transmute(value)
    case value
    when ::AgendaSchedule then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else load_schedule(@casting.transmute(value, :Hash))
    end
  end

  # Mirrors Arcana::Runes::AgendaItem#execute — routes getter reads on
  # AgendaSchedule values + hash-builder calls under AgendaScheduleData
  # blocks, falls back to default Ruby-method dispatch for everything else
  # (e.g. `update!`, `future_agenda_items`).
  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case token_class(line.objname)
    when :AgendaScheduleData
      return send(method_sym, *evalargs(line.args)) if PERMIT_ATTRS.include?(method_sym)
    when :AgendaSchedule
      return token_val(line.objname)[method_sym] if GETTER_ATTRS.include?(method_sym)
    end
    fallback(line)
  end

  # ---- actions / setters ----

  # metadata is deep-merged onto the existing column rather than replaced,
  # matching Arcana::Runes::AgendaItem#update! — a spell that writes one
  # key can't accidentally wipe out sibling travel-chain or other-writer
  # fields.
  def update!(schedule_value, details)
    schedule = transmute(schedule_value)
    return schedule if schedule.blank?

    attrs = params(details)
    return schedule if attrs.empty?
    # On a calendar they can only see, only metadata, as for a single event.
    only_metadata = attrs.keys.map(&:to_sym) == [:metadata]
    return schedule unless only_metadata || schedule.agenda.editable_by?(@casting.user)

    merge_metadata!(schedule, attrs)

    schedule.update!(attrs)
    schedule
  end

  # Same as AgendaItem#travel_mode, for the series.
  def travel_mode(schedule_value)
    mode = transmute(schedule_value)&.travel_mode
    mode.to_s
  end

  def agenda(schedule_value)
    s = transmute(schedule_value)
    return nil unless s

    { id: s.agenda.id, name: s.agenda.name, color: s.agenda.color }
  end

  # Start_at of the next future materialized occurrence under this
  # schedule, or nil if there are none. Used by the Schedule Travel
  # Compute spell to pass a real arrival_time hint to Google Distance
  # Matrix so the cached travel_minutes reflects predicted traffic at
  # the actual arrival window, not the schedule's create time.
  def next_occurrence_at(schedule_value)
    schedule = transmute(schedule_value)
    return nil unless schedule

    schedule.agenda_items
      .where("start_at > ?", ::Time.current)
      .order(:start_at)
      .pick(:start_at)
  end

  # Future (start_at > now) materialized items under this schedule.
  # Phantoms aren't covered here — they materialize lazily on view and
  # the :agenda_item :created invocation goes through the item-level
  # travel spell at that point.
  def future_agenda_items(schedule_value)
    schedule = transmute(schedule_value)
    return [] if schedule.blank?

    schedule.agenda_items
      .where("start_at > ?", ::Time.current)
      .map { |item| item.serialize.with_indifferent_access }
  end

  # ---- [AgendaScheduleData] hash builders ----

  def name(text)
    { name: text }
  end

  def notes(text)
    { notes: text }
  end

  def location(text)
    { location: text }
  end

  def arrive_early_minutes(val)
    { arrive_early_minutes: val.to_i }
  end

  def travel_by(val)
    { travel_by: val.to_s }
  end

  def color(text)
    { color: text }
  end

  def metadata(hash)
    { metadata: @casting.transmute(hash, :Hash) }
  end

  private

  def params(details)
    @casting.transmute(details, :Hash).slice(*PERMIT_ATTRS)
  end

  def merge_metadata!(schedule, attrs)
    return unless attrs.key?(:metadata)

    incoming = attrs[:metadata].to_h.deep_stringify_keys
    existing = (schedule.metadata.presence || {}).deep_stringify_keys
    attrs[:metadata] = existing.deep_merge(incoming)
  end

  def load_schedule(hash)
    return nil if hash.blank?

    id = hash[:id] || hash["id"]
    return nil if id.blank?

    ::AgendaSchedule.where(agenda_id: @casting.user.accessible_agendas.select(:id)).find_by(id: id)
  end
end

# *[AgendaSchedule]
#   .id::Numeric
#   .name::String
#   .kind::String
#   .color::String
#   .location::String
#   .arrive_early_minutes::Numeric
#   .travel_by::String
#   .travel_mode::String
#   .notes::String
#   .starts_on::Date
#   .until_on::Date
#   .metadata::Hash
#   .agenda::Hash
#   .next_occurrence_at::Date
#   .future_agenda_items::Array
#   .update!(content(AgendaScheduleData))::Hash
# *[AgendaScheduleData]
#   #name(String)
#   #notes(String)
#   #location(String)
#   #arrive_early_minutes(Numeric)
#   #travel_by(["car" "bike" "walk" "none" "call"])
#   #color(String)
#   #metadata(Hash)
