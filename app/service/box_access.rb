# Who can see and change which boxes.
#
# The answer is written onto every box as `viewer_ids` (everyone it's shared
# with) and `editor_ids` (the ones who can change it), so checking a box, or
# listing a thousand, reads the row and never walks up the tree. It is worked
# out again here whenever something it depends on changes: a box's sharing, the
# box it is in, or who is in a household.
#
# A box with no sharing of its own is exactly as open as the box it is in, or at
# the top level, as its owner's default (`users.household_box_access`). One with
# its own is that, capped by the box it is in, so nothing inside a box is ever
# more open than the box.
module BoxAccess
  # A sentence for the person who asked, in the page and in a familiar alike.
  class Refused < RuntimeError; end

  Reach = Struct.new(:viewer_ids, :editor_ids) {
    def level(user_id)
      return :editor if editor_ids.include?(user_id)

      viewer_ids.include?(user_id) ? :viewer : :hidden
    end
  }
  Change = Struct.new(:box_key, :parent_key, :before, :after)

  NOBODY = Reach.new([].freeze, [].freeze).freeze
  COLUMNS = %i[param_key parent_key user_id own_sharing viewer_ids editor_ids].freeze

  module_function

  # ---- what a person may do ----

  def edit!(user, box)
    raise Refused, "you can only look at #{box.name}" unless box.editable_by?(user)
  end

  # Moving to nil is out to the top level, which has no sharing to go by, so
  # it's only for the owner.
  def move!(user, box, parent)
    edit!(user, box)
    if parent.nil?
      raise Refused, "only #{box.user.first_name} can take #{box.name} out to the top level" if box.user_id != user.id

      return
    end

    edit!(user, parent)
    raise Refused, "#{box.name} and #{parent.name} are in two people's inventories" if box.user_id != parent.user_id
  end

  # Removing takes the contents too, so they all have to be theirs to remove.
  def remove!(user, box)
    edit!(user, box)
    return if box.user_id == user.id

    locked = box.descendants.any? { |inside| !inside.editable_by?(user) }
    raise Refused, "only #{box.user.first_name} can remove #{box.name}" if locked
  end

  # ---- working it out ----

  # One change at a time per inventory, until the transaction ends. Without it
  # a box filed while its parent is being restricted could keep the old access.
  def lock!(owner_id)
    sql = ["SELECT pg_advisory_xact_lock(hashtext('box_access'), ?)", owner_id]
    ::Box.connection.execute(::Box.sanitize_sql_array(sql))
  end

  # Works out one box and everything in it, or with no `box_key` the owner's
  # whole inventory. Returns the Reach of that box.
  def refresh!(owner_id, box_key=nil)
    ::Box.transaction {
      lock!(owner_id)
      boxes = ::Box.where(user_id: owner_id).select(*COLUMNS).to_a
      reached = boxes.to_h { |box| [box.param_key, Reach.new(box.viewer_ids, box.editor_ids)] }
      changes = changes_from(boxes, reached, box_key, grants_for(owner_id, boxes), default_reach(owner_id))

      changes.group_by(&:after).each { |reach, group|
        ::Box.where(param_key: group.map(&:box_key)).update_all(reach.to_h)
      }
      ::ActiveRecord.after_all_transactions_commit { announce(owner_id, changes) } if changes.any?
      reached[box_key]
    }
  end

  # Everyone whose boxes can be open to these households: who is in them, who
  # just left (`user_ids`), and anyone with a box shared with one.
  def refresh_household!(household_ids, user_ids=[])
    shared = ::BoxShare.where(chore_household_id: household_ids).select(:box_key)
    members = ::ChoreHouseholdMembership.where(chore_household_id: household_ids).pluck(:user_id)
    owned = ::Box.where(param_key: shared).or(::Box.where(user_id: members | user_ids))
    owned.distinct.order(:user_id).pluck(:user_id).each { |owner_id| refresh!(owner_id) }
  end

  # What a box at the top level opens to until sharing is set on it.
  def default_reach(owner_id)
    level = ::User.where(id: owner_id).pick(:household_box_access)
    return NOBODY if level.nil? || level == "hidden"

    home = ::ChoreHouseholdMembership.where(user_id: owner_id).select(:chore_household_id)
    others = ::ChoreHouseholdMembership.where(chore_household_id: home).where.not(user_id: owner_id).pluck(:user_id)
    reach_of(others.index_with(level))
  end

  # Walks down the tree, updating `reached` as it goes so each box is capped by
  # the fresh answer for the one above it.
  def changes_from(boxes, reached, box_key, grants, default)
    children = boxes.group_by(&:parent_key)
    queue = box_key ? boxes.select { |box| box.param_key == box_key } : children[nil].to_a
    changes = []
    while (box = queue.shift)
      above = (reached.fetch(box.parent_key, NOBODY) if box.parent_key.present?)
      before = reached[box.param_key]
      after = box.own_sharing ? cap(grants.fetch(box.param_key, NOBODY), above) : (above || default)
      reached[box.param_key] = after
      changes << Change.new(box.param_key, box.parent_key, before, after) if before != after
      queue.concat(children[box.param_key].to_a)
    end
    changes
  end

  def cap(reach, above)
    return reach if above.nil?

    Reach.new(reach.viewer_ids & above.viewer_ids, reach.editor_ids & above.editor_ids)
  end

  # What each box's own sharing asks for, as people. A household line counts
  # only while the owner is in that household too.
  def grants_for(owner_id, boxes)
    customized = boxes.select(&:own_sharing).map(&:param_key)
    return {} if customized.empty?

    shares = ::BoxShare.where(box_key: customized).to_a
    members = members_of(shares.filter_map(&:chore_household_id).uniq)
    members.select! { |_household_id, ids| ids.include?(owner_id) }

    shares.group_by(&:box_key).transform_values { |lines|
      homes, people = lines.partition(&:chore_household_id)
      levels = {}
      homes.each { |line| members.fetch(line.chore_household_id, []).each { |id| levels[id] = line.permission } }
      people.each { |line| levels[line.user_id] = line.permission }
      reach_of(levels.except(owner_id))
    }
  end

  def members_of(household_ids)
    rows = ::ChoreHouseholdMembership.where(chore_household_id: household_ids).pluck(:chore_household_id, :user_id)
    rows.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
  end

  def reach_of(levels)
    seen = levels.reject { |_id, level| level.to_s == "hidden" }
    Reach.new(seen.keys.sort, seen.select { |_id, level| level.to_s == "editor" }.keys.sort)
  end

  # ---- telling open pages ----

  def send_to(user_id, data)
    ActionCable.server.broadcast("inventory_#{user_id}_channel", { **data, timestamp: Time.current.to_i })
  end

  # Only the top of a branch is sent when it appears or goes: what's inside is
  # loaded, or leaves, along with it.
  def announce(owner_id, changes)
    send_sharing(owner_id, ::Box.where(param_key: changes.map(&:box_key)))
    people = changes.flat_map { |change| change.before.viewer_ids | change.after.viewer_ids }.uniq
    ::User.where(id: people).find_each { |person| announce_to(person, changes) }
  end

  def announce_to(person, changes)
    lost, gained, changed = [], [], {}
    changes.each { |change|
      was, now = change.before.level(person.id), change.after.level(person.id)
      next if was == now

      if now == :hidden
        lost << change
      elsif was == :hidden
        gained << change
      else
        changed[change.box_key] = now
      end
    }

    tops(lost).each { |box_key|
      send_to(person.id, { box: { id: box_key, param_key: box_key, deleted: true }, action: :destroy })
    }
    ::Box.where(param_key: tops(gained)).with_photos.includes(:user).to_a.each { |box|
      send_to(person.id, { box: box.serialize(viewer: person), action: :create })
    }
    send_to(person.id, { access: changed }) if changed.any?
  end

  # The marks and the "shared with" line on the owner's own page.
  def send_sharing(owner_id, boxes)
    owner = ::User.find_by(id: owner_id)
    return if owner.nil?

    wire = boxes.to_a.to_h { |box| [box.param_key, box.sharing_wire(owner)] }
    send_to(owner_id, { sharing: wire }) if wire.any?
  end

  def tops(changes)
    all = changes.to_set(&:box_key)
    changes.reject { |change| all.include?(change.parent_key) }.map(&:box_key)
  end
end
