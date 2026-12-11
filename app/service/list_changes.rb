# Carries out changes made on a list page or the Lists app, each exactly once.
#
# A change is written on the device before it is drawn and sent until the
# server answers for it, from the page and, in the app, from the phone's own
# background upload too. Both copies carry the uuid minted at the tap, so the
# second to arrive gets the first one's answer and changes nothing. The row in
# `list_changes` is written in the same transaction as the change itself: two
# copies racing each other meet at its unique index, and the loser's change is
# rolled back with it.
#
# An item added offline has no id yet, so later changes to it name it
# `client:<uuid of the add>`, which the add stored on the row as `client_id`.
#
# A tick carries when it was pressed. It only lands if it is newer than the
# item's last tick from anywhere (`checked_at`), so a phone that was offline at
# 9:00 can't undo what the laptop did at 9:05.
class ListChanges
  KINDS = [:add, :check, :uncheck, :remove, :edit].freeze
  EDITABLE = [:name, :category, :important, :permanent, :section_id].freeze
  CLIENT_REF = /\Aclient:(?<uuid>[0-9a-f-]{36})\z/i
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  def self.apply_all!(user, changes)
    Array(changes).map { |change| apply!(user, change) }
  end

  def self.apply!(user, change)
    new(user, change).apply!
  end

  def initialize(user, change)
    @user = user
    @change = change.to_h.deep_symbolize_keys
  end

  def apply!
    return refuse(:invalid) unless uuid.match?(UUID) && kind.in?(KINDS)

    existing = ListChange.find_by(uuid: uuid)
    return duplicate(existing) if existing

    list = user.lists.find_by(id: change[:list_id])
    return refuse(:missing) if list.nil?

    record = ListChange.transaction {
      item, result = carry_out(list)
      ListChange.create!(
        uuid:       uuid,
        user:       user,
        list:       list,
        list_item:  item,
        kind:       kind,
        payload:    change.except(:uuid),
        pressed_at: pressed_at,
        result:     result,
      )
    }
    record.answer
  rescue ActiveRecord::RecordNotUnique
    duplicate(ListChange.find_by!(uuid: uuid))
  end

  private

  attr_reader :user, :change

  def uuid = change[:uuid].to_s.downcase
  def kind = change[:kind].to_s.to_sym

  def pressed_at
    @pressed_at ||= (Time.zone.parse(change[:pressed_at].to_s) rescue nil) || Time.current
  end

  def duplicate(record)
    record.answer.merge(duplicate: true)
  end

  def refuse(status)
    { uuid: uuid, status: status, item_id: nil }
  end

  # Returns [item, result]. A change whose item is gone is answered rather than
  # raised: the device drops it either way, and keeping it would retry forever.
  def carry_out(list)
    return add(list) if kind == :add

    item = find_item(list)
    return [nil, :missing] if item.nil?

    case kind
    when :check, :remove then tick(item, true)
    when :uncheck then tick(item, false)
    when :edit then edit(item)
    end
  end

  def add(list)
    name = change[:name].to_s.strip
    return [nil, :invalid] if name.blank?

    attrs = list.new_item_attributes(name, section_id: change[:section_id])
    items = list.list_items
    item = items.with_deleted.find_by(client_id: uuid)
    item ||= items.by_name_then_update(attrs)
    return [nil, :invalid] unless item&.persisted?

    item.update_column(:client_id, uuid) if item.client_id.blank?
    [item, :applied]
  end

  def find_item(list)
    ref = change[:item].to_s
    items = list.list_items.with_deleted
    client = ref.match(CLIENT_REF)
    return items.find_by(client_id: client[:uuid].downcase) if client

    items.find_by(id: ref.to_i) if ref.match?(/\A\d+\z/)
  end

  def tick(item, checked)
    return [item, :stale] if item.checked_at.present? && item.checked_at > pressed_at

    was_deleted = item.deleted?
    item.checked_at = pressed_at
    item.checked = checked
    item.save! if item.changed?
    item.notify_arcana(item.deleted? ? :removed : :added) unless was_deleted == item.deleted?
    [item, :applied]
  end

  def edit(item)
    field = change[:field].to_s.to_sym
    return [item, :invalid] unless field.in?(EDITABLE)

    item.update!(field => change[:value])
    item.notify_arcana(:changed)
    [item, :applied]
  end
end
