# == Schema Information
#
# Table name: list_items
#
#  id             :integer          not null, primary key
#  amount         :integer
#  category       :string
#  checked_at     :datetime
#  deleted_at     :datetime
#  formatted_name :text
#  important      :boolean          default(FALSE)
#  name           :text
#  permanent      :boolean          default(FALSE)
#  sort_order     :integer
#  created_at     :datetime
#  updated_at     :datetime
#  client_id      :uuid
#  list_id        :integer
#  section_id     :bigint
#

class ListItem < ApplicationRecord
  include Dispellable

  # The order moves whenever a neighbour does, and the formatted name follows
  # the name.
  dispellable label: ->(item) { [item.name, item.list&.name].compact.join(" on ") },
    ignore: [:sort_order, :formatted_name]

  attr_accessor :do_not_broadcast
  # Set when the Claude Code hooks remove their own row on a state change - a
  # row being REPLACED, not one somebody read and cleared. See #ack_pet.
  attr_accessor :quiet_for_pet

  belongs_to :list
  belongs_to :section, optional: true
  # The change ledger outlives a hard-deleted item: its uuid still has to answer
  # a replayed change as a duplicate, it just no longer has an item to name.
  has_many :list_changes, dependent: :nullify

  before_save :set_sort_order, :normalize_values, :stamp_checked_at
  after_commit :broadcast_commit
  after_update_commit :ack_pet, if: -> { saved_change_to_deleted_at? && deleted? }
  after_commit :sync_familiar_checklists, if: -> { previously_new_record? || saved_change_to_deleted_at? }

  validates :name, presence: true

  default_scope { where(deleted_at: nil) }

  # The state the Claude Code hooks put after a session's label: `>memory Done`,
  # `>keyb …`. See ~/.claude/hooks/list-state.sh.
  CLAUDE_ROW_STATE = /(?:\A|\s+)(?:…|\.{3}|Done|Permission|Error|Rate limited|Stopped|Stalled)\s*\z/i

  scope :ordered, -> { order("list_items.sort_order DESC NULLS LAST") }
  scope :important, -> { where(important: true) }
  scope :unimportant, -> { where.not(important: true) }

  # The shape a name is COMPARED in — lowercase, and the punctuation people
  # vary on dropped. `formatted_name` is this applied and stored; anything
  # matching an outside name against an item has to apply the same thing or it
  # is comparing against a column it can't reproduce.
  def self.format_name(name)
    name.to_s.downcase.gsub(/[ '",.]/i, "")
  end

  def self.by_formatted_name(name)
    find_by(formatted_name: format_name(name))
  end

  # Find-then-create isn't atomic: two deliveries of the same add a few hundred
  # ms apart both miss the row and both create it. Holding the parent list's row
  # lock serializes adds to one list, so the second finds what the first made.
  def self.locking_list
    list_id = new.list_id
    return yield if list_id.nil?

    transaction {
      List.lock.find_by(id: list_id)
      yield
    }
  end

  def self.by_name_then_update(params)
    item = locking_list {
      old_item = by_data(params)
      next create(params) if old_item.blank?

      old_item.update(params.merge(deleted_at: nil, sort_order: nil))
      old_item
    }
    item.notify_arcana(:added)
  end

  def self.by_data(params, deleted: true)
    q = deleted ? with_deleted : all
    if params.is_a?(Hash) || params.is_a?(ActionController::Parameters)
      q.find_by(id: params[:id]) || q.by_formatted_name(params[:name])
    else
      q.by_formatted_name(params.to_s)
    end
  end

  def self.add(full_item_name)
    section = nil
    if (section_name = full_item_name[/^\s*\[(.*?)\]/, 1]).present?
      if (list_id = new.list_id).present? # extract list_id from scoped query
        section = Section.where_soft_name(section_name).find_by(list_id: list_id)
      end
    end

    item_name = full_item_name.sub(/\[#{section_name}\]\s*/, "").squish if section.present?
    item_name ||= full_item_name

    item = locking_list {
      old_item = by_data(item_name)
      old_item ||= by_data(full_item_name) if item_name != full_item_name
      next create(name: item_name, section: section) if old_item.blank?

      old_item.section = section if section.present?
      old_item.update(name: item_name, deleted_at: nil, sort_order: nil) if old_item.name != item_name || old_item.deleted_at? || old_item.sort_order != old_item.list.max_order
      old_item.update(section: section) if old_item.section != section && section.present?
      old_item
    }
    item.notify_arcana(:added)
  end

  def self.remove(item_name)
    old_item = by_data(item_name, deleted: false) || by_data(item_name)
    return if old_item.nil?

    old_item.notify_arcana(:removed) if old_item.soft_destroy
    old_item
  end

  def self.toggle(item_name)
    old_item = by_data(item_name)

    if old_item.present? && !old_item.deleted?
      old_item.soft_destroy
      old_item.notify_arcana(:removed)
    elsif old_item.present?
      old_item.update({ name: item_name }.merge(deleted_at: nil, sort_order: nil))
      old_item.notify_arcana(:added)
    else
      create(name: item_name).notify_arcana(:added)
    end
  end

  def serialize(opts={})
    super({
      only: [
        :id,
        :name,
        :category,
        :section_id,
        :important,
        :permanent,
        :sort_order,
        :deleted_at,
      ],
    }.merge(opts))
  end

  # The payload every `:item` invocation matches against — model paths and both
  # controllers go through here, so this is the one place that decides what an
  # attunement can filter on.
  #
  # `section` is nested for the same reason `list` is: people write
  # `item:section:name:/^Ocs-Backend$/`, not the id. The bare `section_id` from
  # `serialize` is unusable in an attunement written by hand or by the familiar, and
  # because Arcana::AttunementMatch can only check that an attunement PARSES — never
  # that its keys exist in the payload — an attunement filtering on the missing key
  # validated fine, saved fine, and then sat there silently never firing.
  # Absent for an unsectioned item (Rails drops a nil association from
  # `include`), which is the same nothing-to-match as a name that differs.
  def arcana_serialize(additional={})
    serialize(include: {
      list:    { only: [:id, :name, :description] },
      section: { only: [:id, :name] },
    }).merge(additional)
  end

  # Invoke the same `:item` scope the list controllers invoke, so items
  # created or removed through model paths (Arcana `List.add`/`toggle`/`remove`,
  # SMS, recipes, webhooks, list builders) drive the same automations as
  # UI/API adds. Fires once per list owner (a list can be co-owned), so every
  # owner's spells run regardless of who created the item. No-op when the item
  # never persisted or the list has no owner. Returns self so callers chain.
  def notify_arcana(action)
    return self unless persisted?

    owners = list&.owners
    return self if owners.blank?

    # Serialized ONCE rather than per owner. The payload is identical for all of
    # them - it describes the item, not who's attuned to it - and building it inside
    # the loop meant a co-owned list did the whole thing twice.
    payload = arcana_serialize(action: action)
    owners.each { |owner| ::Arcana.invoke(owner, :item, payload, auth: :invoke) }
    self
  end

  def self.with_deleted
    unscope(where: :deleted_at)
  end

  def deleted?
    deleted_at?
  end

  def soft_destroy
    return if deleted?

    update(deleted_at: Time.current)
  end

  def checked=(new_val)
    if new_val.to_s == "true"
      update(deleted_at: DateTime.current) unless permanent?
    else
      update(deleted_at: nil)
    end
  end

  def options
    {
      important: "When set, this item will automatically appear at the top of the list regardless of the sort order.",
      permanent: "When set, this item will not be removed from list when checking it. Instead, it will appear toggled/selected on your page, but when reloading the page the item will still be present. This also prevents the item from being removed on other user's pages that are sharing the list.",
    }
  end

  private

  def set_sort_order
    self.sort_order ||= list.max_sort_order + 1
  end

  # When the item last went on or came off the list, from anywhere. A tick
  # that carries its own press time (ListChanges) sets it itself.
  def stamp_checked_at
    return unless will_save_change_to_deleted_at?
    return if will_save_change_to_checked_at?

    self.checked_at = Time.current
  end

  def normalize_values
    self.formatted_name = self.class.format_name(name)
    self.category = category.squish.titleize.presence if category
    true
  end

  # A row cleared off the owner's Claude list tells terminal-pet the session was
  # seen: `pet ack <label> <section>`. Only rows that were removed by hand - the
  # hooks delete and repost a row on every state change, and acking those would
  # clear a session's alert the moment it went up.
  def ack_pet
    return if quiet_for_pet
    return unless list&.parameterized_name == "claude" && list.owned_by_user?(::User.me)

    label = name.to_s.sub(/\A\s*>+/, "").squish.sub(CLAUDE_ROW_STATE, "")
    # A bare `ack` acknowledges every session, so a row with nothing left of its
    # name says nothing at all.
    return if label.blank?

    PetWorker.tell(:ack, label.split, section&.name.to_s.split)
  end

  # A familiar's card showing this list ticks the row when the item comes off it,
  # however it came off, and unticks it when the item goes back on.
  def sync_familiar_checklists
    ::Familiar::ListChecklist.sync!(list)
  end

  # The list-wide snapshots go out through List#broadcast! rather than a second
  # copy of it here. They have to be stamped, and a stamp applied in two places
  # is a stamp that drifts.
  def broadcast_commit
    return if do_not_broadcast

    list_item_attrs = attributes.symbolize_keys.slice(:important, :permanent, :category, :name)
    ActionCable.server.broadcast "list_item_#{id}_channel", { list_item: list_item_attrs }

    list.broadcast!
  end
end
