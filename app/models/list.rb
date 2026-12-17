# == Schema Information
#
# Table name: lists
#
#  id                 :integer          not null, primary key
#  description        :text
#  icon               :string
#  icon_color         :string
#  icon_png           :binary
#  important          :boolean          default(FALSE)
#  name               :string(255)
#  parameterized_name :text
#  show_deleted       :boolean
#  version            :bigint           default(0), not null
#  created_at         :datetime
#  updated_at         :datetime
#

class List < ApplicationRecord
  include HomeScreenIcon

  attr_accessor :do_not_broadcast, :response

  # Ahead of the items, so their nullify has nothing left to touch.
  has_many :list_changes, dependent: :delete_all
  has_many :list_items, -> { ordered }, dependent: :destroy
  has_many :deleted_list_items, -> { ordered.with_deleted }, class_name: "ListItem", dependent: :destroy
  has_many :sections, -> { order(sort_order: :desc) }, dependent: :destroy
  has_many :user_lists, dependent: :destroy
  has_many :users, through: :user_lists
  has_many :list_builders, dependent: :destroy

  validates :name, presence: true

  before_save -> { self.parameterized_name = name.parameterize }

  scope :important, -> { where(important: true) }
  scope :unimportant, -> { where.not(important: true) }
  scope :by_param, ->(name) { where(parameterized_name: name.parameterize) }

  def self.by_name_for_user(name, user)
    if name.match?(/^\s*\d+\s*$/)
      list = user.ordered_lists.find_by(id: name.squish)
      return list if list
    end
    intro_regexp = /\b(to|for|from|on|in|into)\b/
    my_rx = /\b(the|my)\b/
    list_rx = /\b(list)\b/
    list_intro = name =~ intro_regexp

    found_list = user.ordered_lists.ilike(name: name.to_s.squish).first
    found_list ||= user.ordered_lists.find { |try_list|
      found_msg = name =~ /( #{intro_regexp})?( #{my_rx})?( ?\b#{Regexp.quote(try_list.name.gsub(/[^a-z0-9 ]/i, ""))}\b)( #{list_rx})?/i

      found_msg.present? && found_msg >= 0
    }
  end

  def self.find_and_modify(user, msg)
    return "User not found" if user.blank?

    list = by_name_for_user(msg, user) || user.default_list

    return "List not found" if list.blank?

    intro_regexp = /\b(to|for|from|on|in|into)\b/
    my_rx = /\b(the|my)\b/
    list_rx = /\b(list)\b/
    list_intro = name =~ intro_regexp
    msg = msg.sub(/( #{intro_regexp})?( #{my_rx})? ?#{Regexp.quote(list.name.gsub(/[^a-z0-9 ]/i, ""))}( #{list_rx})?/i, "")
    msg = msg.sub(/ #{my_rx} #{list_rx}/i, "")
    msg = "" if msg.downcase == list.name.downcase

    list.modify_from_message(msg)
  end

  def self.serialize(opts={})
    includes(:sections, :list_items).map { |list| list.serialize(opts) }
  end

  def serialize(opts={})
    serialized_opts = {
      only:    [
        :id,
        :name,
        :description,
        :important,
        :parameterized_name,
        :show_deleted,
        :version,
      ],
      include: {
        sections:   {
          only: [
            :id,
            :name,
            :color,
            :sort_order,
          ],
        },
        list_items: {
          only: [
            :id,
            :name,
            :category,
            :important,
            :permanent,
            :sort_order,
            :section_id,
            :deleted_at,
          ],
        },
      },
    }

    serialized_opts[:include][:deleted_list_items] = serialized_opts[:include].delete(:list_items) if opts[:with_deleted]

    super(serialized_opts).tap { |json|
      json[:items] = json.delete(:list_items) || json.delete(:deleted_list_items)
    }
  end

  def max_sort_order
    [list_items.with_deleted.maximum(:sort_order).to_i, sections.maximum(:sort_order).to_i].max
  end

  def sectioned_objects
    objects = []
    to_be_sorted = []
    mapped_sections = {}
    (ordered_items + sections.ordered).sort_by(&:sort_order).reverse.each do |obj|
      if obj.is_a?(ListItem)
        if obj.section_id.blank?
          objects << { type: :item, object: obj }
        else
          to_be_sorted << obj
        end
      elsif obj.is_a?(Section)
        mapped_sections[obj.id] = { type: :section, object: obj, items: [] }
        objects << mapped_sections[obj.id]
      end
    end

    to_be_sorted.each do |item|
      mapped_sections[item.section_id][:items] << item if mapped_sections[item.section_id].present?
    end

    objects
  end

  def show_sectioned_objects
    sectioned_objects.map { |obj|
      obj.deep_transform_values { |v|
        v.is_a?(ApplicationRecord) ? "[#{v.sort_order}] #{v.id}: #{v.name}" : v
      }
    }
  end

  def ordered_items
    items = list_items
    items = items.with_deleted if show_deleted?
    items.ordered
  end

  def owner
    user_lists.find_by(is_owner: true).try(:user)
  end

  def owners
    users.where(user_lists: { is_owner: true })
  end

  def owned_by_user?(user)
    !!user_lists.where(user_id: user.try(:id)).first.try(:is_owner?)
  end

  def default_for_user?(user)
    !!user_lists.find_by(user_id: user.try(:id)).try(:default?)
  end

  def collaborators
    users.where(user_lists: { is_owner: [nil, false] })
  end

  def add_items(*item_names)
    [item_names].flatten.map { |item_hash|
      next if item_hash&.dig(:name).blank?

      list_items.by_name_then_update(item_hash)
    }
  end

  def max_order
    list_items.with_deleted.maximum(:sort_order).to_i + 1
  end

  # What a typed line becomes. "[Produce] apples" files the item under the
  # Produce section when the list has exactly one by that name, and otherwise
  # reads the brackets as its category.
  def new_item_attributes(name, section_id: nil, category: nil)
    attrs = { name: name.to_s, section_id: section_id.presence, category: category.presence }
    attrs = attrs.compact
    return attrs if category.present?

    match = name.to_s.match(/\A\s*\[(.+)\]\s*([^(\[]+)\s*\z/m)
    return attrs if match.nil? || match[2].blank?

    bracket, rest = match[1], match[2]
    found = sections.where_soft_name(bracket)
    return attrs.merge(section_id: found.first.id, name: rest) if found.one?

    attrs.merge(category: bracket, name: rest)
  end

  delegate :add, to: :list_items
  delegate :remove, to: :list_items
  delegate :toggle, to: :list_items

  # `add` on an item that's already on the list still re-saves it to the top
  # and fires :added. For a caller that re-asserts the same item on every
  # check, this leaves a present item alone and only adds a missing one.
  def ensure_item(name)
    list_items.by_formatted_name(name) || add(name)
  end

  def sort_items!(sort=nil, order=:asc)
    return if sort.blank?

    order = order.to_s.downcase.to_sym
    order = :asc unless order == :desc
    items = (
      case sort.to_s.downcase.to_sym
      when :name
        list_items.with_deleted.order("list_items.name #{order}")
      when :reverse
        list_items.with_deleted.order("list_items.sort_order ASC") # Order is backwards
      when :category
        list_items.with_deleted.order("list_items.category #{order} NULLS LAST")
      when :shuffle
        list_items.with_deleted.order("RANDOM()")
      end
    )

    items&.reverse&.each_with_index do |list_item, idx|
      list_item.update(sort_order: idx, do_not_broadcast: true)
    end
    broadcast!
  end

  def add=(str)
    add(str)
  end

  def remove=(str)
    remove(str)
  end

  def message=(str)
    @response = modify_from_message(str)
  end

  def modify_from_message(msg)
    return "List doesn't exist yet" unless persisted?

    msg = msg.to_s
    response_messages = []
    action, item_names = split_action_and_items_from_msg(msg)

    case action
    when :add
      items = item_names.map { |item_name|
        list_items.by_name_then_update(name: item_name)
      }.select(&:persisted?)
      return "No items added." if items.none?

      return "#{name}:#{ordered_items.map { |item| "\n - #{item.name}" }.join}"
    when :remove
      not_destroyed = []
      destroyed_items = []
      item_names.each do |item_name|
        item = list_items.by_formatted_name(item_name)
        next if item.blank?

        if item.soft_destroy
          destroyed_items << item
        else
          not_destroyed << item_name.squish
        end
      end
      response = []

      response << "Could not remove #{not_destroyed.to_sentence} from #{name}." if not_destroyed.any?
      response << "#{name}:#{ordered_items.map { |item| "\n - #{item.name}" }.join}"
      response << "<No items>" if ordered_items.none?
      return response.join("\n") if response.any?
    when :clear
      items = list_items.destroy_all
      return "Removed all items from #{name}: \n - #{items.map(&:name).join("\n - ")}"
    else
      if (items = ordered_items).any?
        return "#{name}:#{ordered_items.map { |item| "\n - #{item.name}" }.join}"
      else
        return "There are no items in #{name}."
      end
    end
    "Something went wrong."
  end

  def split_action_and_items_from_msg(msg)
    action = ""
    items = []

    msg = msg.gsub("+", " add ").gsub("-", " remove ")
    [:clear, :remove, :add].each do |try_action|
      action = try_action if check_string_starts_word?(msg, try_action)
    end

    msg = msg.sub(/#{action}:?/i, "")
    items = items_from_message(msg)

    [action, items]
  end

  def check_string_contains_word?(sentence, word)
    (sentence =~ regex_for_individual_word(word)).try(:positive?)
  end

  def check_string_starts_word?(sentence, word)
    sentence.gsub(/[^a-zA-Z]/, "").downcase.starts_with?(word.to_s.downcase)
  end

  def regex_for_individual_word(word)
    /\b#{word}\b/
  end

  def items_from_message(msg)
    new_text = msg.dup
    new_text.gsub!(regex_for_individual_word(:add), " ")
    new_text.gsub!(regex_for_individual_word(:remove), " ")
    new_text.gsub!(regex_for_individual_word(:to), " ")
    new_text.gsub!(regex_for_individual_word(:from), " ")
    new_text.gsub!(regex_for_individual_word(:the), " ")
    new_text.split(/\n|,| and /).map { |w| w.squish.presence }.compact
  end

  def fix_list_items_order
    list_items.with_deleted.ordered.each_with_index do |list_item, idx|
      list_item.update(sort_order: idx, do_not_broadcast: true)
    end
  end

  # Every broadcast carries the WHOLE list, so the last one to arrive is what
  # the page shows — and ActionCable hands each broadcast to its own
  # worker-pool thread (four by default), so snapshots published milliseconds
  # apart can reach a socket in any order. Three items added in a row (the
  # Before Bed reminder does exactly that at 9pm) publish three snapshots, and
  # the one-item snapshot landing after the three-item one leaves two items
  # missing until something else bumps the list.
  #
  # `timestamp` is what lets a client throw away a snapshot older than the one
  # it has already drawn. It is MILLISECONDS: the whole point is telling apart
  # broadcasts that fall inside the same second, which the seconds it used to
  # carry could not do.
  #
  # `changed: false` is a page asking for the list as it stands (a page that
  # just connected), which moves no version and wakes no widget.
  def broadcast!(changed: true)
    # A list being destroyed takes its items with it, and each of those commits
    # tries to announce the list it came from, which is frozen by then.
    return if do_not_broadcast || destroyed?

    reset_snapshot_associations
    bump_version! if changed
    json = serialize
    ActionCable.server.broadcast(
      "list_#{id}_json_channel",
      { list_data: json, timestamp: broadcast_stamp, version: version },
    )

    rendered_message = ListsController.render template: "list_items/index", locals: { list: self }, layout: false
    ActionCable.server.broadcast(
      "list_#{id}_html_channel",
      { list_html: rendered_message, timestamp: broadcast_stamp, version: version },
    )
    ::Familiar::HearthList.broadcast!(self)
    # A list widget on a phone isn't on the socket; it is told to ask again.
    ::AppPush.reload_widgets_later(users.to_a) if changed
  end

  # Stamped AFTER the read that produced the snapshot, never before. The stamp
  # has to order the READS: taken first, a slow serialize would carry an early
  # stamp and lose to the staler snapshot that overtook it, which is the bug
  # again with extra steps.
  def broadcast_stamp
    (Time.current.to_f * 1000).round
  end

  # Every change that reaches a page goes out through #broadcast!, so moving
  # the version here is what lets a device holding a copy ask "has it moved
  # since?" without being sent the list. Milliseconds, and never backwards: two
  # broadcasts inside the same millisecond still step it on.
  def bump_version!
    self.version = [broadcast_stamp, version.to_i + 1].max
    update_column(:version, version) if persisted?
  end

  # A snapshot describes the DATABASE, never whatever this object happened to
  # read earlier. `list_items` memoizes on first read, so a List that stays in
  # memory across several writes serializes the collection as it looked BEFORE
  # them.
  #
  # That is what empties the 9pm Before Bed run. Spell 512 holds one
  # `List.find("Before Bed")` and calls `add` on it three times; the first add
  # loads the association, and the second and third then broadcast the
  # one-item collection that first read cached. Three snapshots go out, all of
  # them saying the list holds only "Pickup Whisper Dinner", and the page shows
  # exactly that until it is reloaded. Nothing about it looks like staleness
  # from the outside — the rows are in the database the whole time.
  #
  # Both collections and `sections`, because the HTML render below walks
  # `sectioned_objects`, which reads all of them.
  def reset_snapshot_associations
    [:list_items, :deleted_list_items, :sections].each { |name| association(name).reset }
  end
end
