# The Sharing section of a box: who is on it, what each could be given, and
# changing it. Only ever for the box's owner.
#
# Nothing offered here is more open than the box it is in, and BoxAccess caps
# whatever is stored, so a limit set later further up still holds.
class BoxSharing
  LABELS = { hidden: "No access", viewer: "View", editor: "Edit" }.freeze
  RANK = { hidden: 0, viewer: 1, editor: 2 }.freeze

  Row = Struct.new(:name, :user_id, :value, :options, keyword_init: true)

  attr_reader :box

  delegate :parent, to: :box

  def initialize(box)
    @box = box
    @owner = box.user
  end

  # Whether it goes by the box it is in, or at the top level by its owner's
  # default, rather than sharing of its own.
  def matching?
    !box.own_sharing
  end

  def matches_name
    parent ? parent.name : "default"
  end

  def rows
    [household_row, *people.map { |person| person_row(person) }].compact
  end

  # Who can open it as things stand, for a box with no sharing of its own.
  def reached
    ::User.where(id: box.viewer_ids).map { |person| [person.first_name, LABELS[reach.level(person.id)]] }.sort
  end

  def match!
    change {
      ::BoxShare.where(box_key: box.param_key).delete_all
      box.update_columns(own_sharing: false)
    }
  end

  # Starts from what already applies, so turning it on changes nobody's access.
  def customize!
    change {
      next if box.own_sharing

      source = ::Box.where(param_key: box.hierarchy_ids, own_sharing: true).max_by(&:level)
      source ? copy_lines_from(source) : write_default
      box.update_columns(own_sharing: true)
    }
  end

  # A blank permission takes the line off: no access for the household or a
  # friend, and back to the household's level for someone in it.
  def set!(permission, user_id: nil)
    change {
      raise BoxAccess::Refused, "it's the same as #{matches_name}" if matching?

      target = user_id ? { user_id: person!(user_id).id } : { chore_household_id: household!.id }
      line = ::BoxShare.where(target.merge(box_key: box.param_key))
      permission.blank? ? line.delete_all : write_line(target, level!(permission, user_id))
    }
  end

  # Someone it could be shared with, by first name, username, or what they're
  # called in the owner's contacts.
  def person_named(name)
    wanted = name.to_s.strip.downcase
    return if wanted.blank?

    people.find { |person| person.first_name.to_s.downcase == wanted } ||
      people.find { |person| person.username.to_s.downcase == wanted } ||
      @owner.contacts.where("LOWER(name) = ?", wanted).where.not(friend_id: nil).first&.friend
  end

  # Raises when `set!` would refuse it.
  def check!(permission, user_id: nil)
    user_id ? person!(user_id) : household!
    level!(permission, user_id) if permission.present?
  end

  # Nobody but its owner.
  def only_owner!
    put_back!(own_sharing: true, lines: [])
  end

  # What `put_back!` needs to undo a change.
  def snapshot
    { own_sharing: box.own_sharing, lines: lines.map { |line| line.slice(:user_id, :chore_household_id, :permission) } }
  end

  def put_back!(before)
    saved = before.to_h.with_indifferent_access
    change {
      ::BoxShare.where(box_key: box.param_key).delete_all
      Array(saved[:lines]).each { |line|
        write_line(line.slice(:user_id, :chore_household_id).compact.symbolize_keys, line[:permission])
      }
      box.update_columns(own_sharing: saved[:own_sharing])
    }
  end

  private

  # The limits are read under the same lock the answer is written under.
  def change
    ::Box.transaction {
      BoxAccess.lock!(box.user_id)
      start_over
      yield
      BoxAccess.refresh!(box.user_id, box.param_key)
    }
    start_over
    box.broadcast!
    self
  end

  def start_over
    box.reload
    @owner = box.user
    @lines = @people = @reach = @above = nil
  end

  def copy_lines_from(source)
    source.shares.each { |line|
      write_line(
        line.user_id ? { user_id: line.user_id } : { chore_household_id: line.chore_household_id },
        line.permission,
      )
    }
  end

  def write_default
    level = @owner.household_box_access
    write_line({ chore_household_id: household.id }, level) if household && level != "hidden"
  end

  def write_line(target, permission)
    ::BoxShare.upsert(
      { box_key: box.param_key, permission: permission, **target },
      unique_by: [:box_key, target.keys.first],
    )
  end

  def level!(permission, user_id)
    level = permission.to_s.to_sym
    known = user_id ? RANK.keys : %i[viewer editor]
    raise BoxAccess::Refused, "that isn't a share level" unless known.include?(level)

    allowed = user_id ? limit_for(user_id.to_i) : household_limit
    raise BoxAccess::Refused, "it can't be more open than #{parent.name}" if RANK[level] > RANK[allowed]

    level
  end

  def household = @owner.chore_household

  def household!
    household || raise(BoxAccess::Refused, "there's no household to share with")
  end

  def person!(id)
    people.find { |person| person.id == id.to_i } ||
      raise(BoxAccess::Refused, "that person isn't in your household or contacts")
  end

  # The household first, then friends, then anyone already on the box.
  def people
    @people ||= (
      housemates = household ? household.members.order(:id).to_a : []
      found = housemates + @owner.friends.order(:id).to_a + ::User.where(id: lines.filter_map(&:user_id)).to_a
      found.uniq.reject { |person| person.id == @owner.id }
    )
  end

  def housemate?(person) = household.present? && person.chore_household_id == household.id

  def lines = @lines ||= ::BoxShare.where(box_key: box.param_key).to_a

  def reach = @reach ||= BoxAccess::Reach.new(box.viewer_ids, box.editor_ids)

  def above = @above ||= BoxAccess::Reach.new(parent.viewer_ids, parent.editor_ids)

  def limit_for(user_id) = parent ? above.level(user_id) : :editor

  # As high as anyone in the household could go. Each of them is still capped
  # at their own limit.
  def household_limit
    return :editor if parent.nil?

    others = household!.member_user_ids - [@owner.id]
    others.map { |id| above.level(id) }.max_by { |level| RANK[level] } || :hidden
  end

  def lower(*levels) = levels.map(&:to_sym).min_by { |level| RANK[level] }

  def household_level
    line = lines.find { |share| household && share.chore_household_id == household.id }
    line ? line.permission.to_sym : :hidden
  end

  def household_row
    return if household.nil? || household.members.where.not(id: @owner.id).none?

    limit = household_limit
    value = lower(household_level, limit)
    Row.new(name: "Household", value: (value unless value == :hidden), options: options(limit, LABELS[:hidden]))
  end

  def person_row(person)
    limit = limit_for(person.id)
    line = lines.find { |share| share.user_id == person.id }
    home = housemate?(person)
    return if limit == :hidden && !home && line.nil?

    value = lower(line.permission, limit) if line
    value = nil if value == :hidden && !home
    default = home ? "Same as household (#{LABELS[lower(household_level, limit)]})" : LABELS[:hidden]
    choices = options(limit, default)
    choices.insert(1, [LABELS[:hidden], :hidden]) if home
    Row.new(name: person.first_name, user_id: person.id, value: value, options: choices)
  end

  def options(limit, default)
    levels = %i[viewer editor].select { |level| RANK[level] <= RANK[limit] }
    [[default, ""], *levels.map { |level| [LABELS[level], level] }]
  end
end
