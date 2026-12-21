module Familiar
  # Finding, and naming, things in the physical inventory.
  #
  # The inventory is one tree of `Box` rows where a box and an item are the same
  # kind of row - `empty` is the only difference, and it means "nothing is
  # inside this", which is what makes it an item rather than a container. So
  # "the camping tote" and "the headlamp inside it" resolve through exactly the
  # same path, and moving one into the other is the same write either way.
  #
  # None of it ships in the prompt (Familiar::Features::SECTIONS[:inventory] is
  # empty on purpose - see there). Everything a talent knows about the inventory,
  # it knows because it asked here.
  module Inventory
    module_function

    LIMIT = 15

    # A param_key off a QR label: four to seven characters, no O/I because they
    # were never minted (`Box#set_param_key` excludes 0 and 1 and maps them back
    # on lookup, so a person reading "0" off a label still lands right).
    HANDLE_RX = /\A[A-Z2-9]{4,7}\z/

    # What somebody says for "not inside anything any more". The tree's own
    # word for it on screen is "Everything", which reads as the opposite, so it
    # is in here alongside the plainer ones.
    TOP_LEVEL_WORDS = %w[top everything root none nowhere outside].freeze

    # How big a branch `remove_inventory_item` will take out in one go. The
    # whole subtree is snapshotted onto the proposal button so the dispel can put
    # it back, and that button is a jsonb column on a chat row, not an archive.
    # Past this the honest answer is that the Inventory app should do it.
    REMOVE_CAP = 25

    # Below this a typo is indistinguishable from a different thing entirely.
    # The tree really does hold rows called "AA", "C" and "D" - one edit apart
    # from each other and from half the alphabet - so the nearest-neighbour
    # fallback every other resolver leans on would answer "B" with a confident
    # box of D batteries. Anything this short has to match exactly or not at all.
    FUZZY_FLOOR = 4
    FUZZY_TOLERANCE = 0.34

    # ---- lookup ----

    # A fresh query every time, never `user.boxes`. A has_many caches the
    # moment it's read, and a turn can file something and then move it in the
    # same breath - "start a bin in the attic and put the sleeping bags in it"
    # is two calls against one TalentContext, and off a cached association the
    # second one cannot see what the first one just made.
    def all_for(user)
      user.inventory_boxes.with_photos.includes(:user)
    end

    # Everything matching, nearest-fit first. Used both by `search_inventory`
    # (which shows them) and by `resolve` (which insists on exactly one).
    def matches(user, needle)
      raw = needle.to_s.strip
      return [] if raw.blank?

      pool   = all_for(user).to_a
      needle = raw.delete_prefix("#")

      # A leading `#` is how every row of a search result is labelled, so it
      # means the handle and gets tried first. Without the `#` the handle comes
      # LAST: four capitals is also what a name like "Dice" looks like once
      # it's upcased, and a real box called Dice must not lose to a param_key
      # that happens to spell it.
      handled = by_handle(pool, needle) if raw.start_with?("#")
      return [handled] if handled

      exact = pool.select { |box| box.name.to_s.casecmp?(needle) }
      return exact if exact.any?

      contained = pool.select { |box| box.name.to_s.downcase.include?(needle.downcase) }
      return rank(contained, needle) if contained.any?

      handled = by_handle(pool, needle)
      return [handled] if handled

      near = nearest(pool, needle)
      near ? [near] : []
    end

    # The box a resolved payload points at, read back at execute time. Raises
    # if it's gone between the confirm and the tap, which is the honest answer
    # - the alternative is a receipt for a row that isn't there.
    def find!(user, key)
      user.inventory_boxes.find_by(param_key: key) || raise("that box isn't in the inventory any more")
    end

    # One box, or a raised sentence saying why not. The sentence is what Familiar
    # says back, so it carries the near misses: "there are two called Smellies"
    # with both paths beats picking one, because the wrong tote is a wrong
    # answer that looks exactly like a right one.
    def resolve!(user, needle, verb: "find", arg: :item)
      found = matches(user, needle)
      raise "nothing in the inventory matching #{needle.to_s.strip.inspect}" if found.empty?
      return found.first if found.length == 1

      # Same name in two places is the ordinary shape of an inventory, so an
      # exact tie has to be handed back rather than guessed at.
      tied = found.select { |box| box.name.to_s.casecmp?(needle.to_s.strip.delete_prefix("#")) }
      raise ambiguous(user, tied, needle, verb, arg: arg) if tied.length > 1

      found.first
    end

    # How a path is written: "Desk > Tool Drawer > Top Drawer".
    PATH_SEPARATOR = /\s*[>›]\s*/

    def segments(path)
      path.to_s.split(PATH_SEPARATOR).map(&:strip).compact_blank
    end

    # The box at the end of `path`, walked from its first name down through
    # each box's own contents, so "Desk > Top Drawer" is the drawer in the desk
    # and not the one in the toolbox. The first name is found anywhere, as a
    # single name always is.
    #
    # With `create`, a name that isn't there is made where the path puts it,
    # and the rows made come back in `created`. Without, it raises saying which
    # step is missing. Returns [box, created].
    def walk!(user, path, create: false, verb: "add to", arg: :inside)
      names = segments(path)
      raise "no box named" if names.empty?

      created = []
      box = (
        begin
          resolve!(user, names.first, verb: verb, arg: arg)
        rescue ::Familiar::Ambiguous
          raise
        rescue StandardError
          raise unless create

          made!(user, names.first, nil, created)
        end
      )

      names.drop(1).each { |name|
        box = child_named(user, box, name) || (
          raise("nothing inside #{path_of(box)} called #{name.inspect}") unless create

          made!(user, name, box, created)
        )
      }
      [box, created]
    end

    # Only `parent`'s own contents, and only a close match: the exact name, then
    # the one name containing it, then a single slip of the keyboard. Siblings
    # are named apart by small differences - "Top Drawer" and "Bottom Drawer"
    # are four edits apart - so the usual tolerance would file into the wrong
    # one of a pair instead of making the second.
    def child_named(user, parent, name)
      pool = user.inventory_boxes.where(parent_key: parent.param_key).to_a
      exact = pool.find { |box| box.name.to_s.casecmp?(name) }
      return exact if exact

      contained = pool.select { |box| box.name.to_s.downcase.include?(name.downcase) }
      return contained.first if contained.one?
      return nil if name.length < FUZZY_FLOOR

      pool.find { |box| distance(box.name.to_s.downcase, name.downcase) <= 1 }
    end

    def made!(user, name, parent, created)
      file!(user, parent, name: name).tap { |box| created << box }
    end

    # Every box a talent makes comes through here. One filed into a shared box
    # belongs to whoever shared it.
    def file!(user, parent, **attrs)
      BoxAccess.edit!(user, parent) if parent
      ::Box.create!(user: parent&.user || user, parent_key: parent&.param_key, **attrs)
    end

    # What a box's icon is set to from what somebody asked for: an emoji as
    # itself, one of the household's uploads by name, or the nearest emoji or
    # site icon to a plain word. Nil takes the icon off.
    def icon!(user, words)
      wanted = words.to_s.strip
      return if wanted.downcase.in?(%w[none clear remove])

      upload = ::Familiar::HotLinks.upload(user, wanted)
      return "hicon:#{upload.id}" if upload
      return wanted if wanted.start_with?("ti-") || ::Familiar::HotLinks.glyph?(wanted)

      IconPool.best_match_value(wanted, for_household: user.chore_household) ||
        raise("there's no icon like #{wanted.inspect} - an emoji, one of their uploaded icons by name, or a plain word like tent")
    end

    # Where a path WOULD lead, without making anything: the part that exists
    # and the names still to be made. For saying what a call is about to do
    # before it does it.
    def plan(user, path)
      names = segments(path)
      found = (
        begin
          resolve!(user, names.first, verb: "add to", arg: :inside)
        rescue ::Familiar::Ambiguous
          raise
        rescue StandardError
          nil
        end
      )
      return { found: nil, missing: names } if found.nil?

      rest = names.drop(1)
      while rest.any? && (child = child_named(user, found, rest.first))
        found = child
        rest = rest.drop(1)
      end
      { found: found, missing: rest }
    end

    # The tie, as a choice rather than only a complaint. Each option answers
    # with the box's #HANDLE, which is exact where the name was not, and says
    # where it lives underneath - which is the only thing that tells two boxes
    # called Smellies apart.
    def ambiguous(user, tied, needle, verb, arg: :item)
      shown = tied.first(Familiar::Disambiguation::MAX_OPTIONS)
      where = shown.map { |box| "#{handle(box)} in #{place_for(user, box)}" }
      ::Familiar::Ambiguous.new(
        "there's more than one #{needle.to_s.strip} - #{where.join(", ")}. Ask which one to #{verb}",
        arg:     arg,
        prompt:  "There's more than one #{needle.to_s.strip} in the inventory. Which one?",
        options: shown.map { |box|
          { value: handle(box), label: box.name.to_s, description: "in #{place_for(user, box)}" }
        },
      )
    end

    def by_handle(pool, needle)
      key = needle.to_s.strip.upcase.gsub("0", "O").gsub("1", "I")
      return nil unless key.match?(HANDLE_RX)

      pool.find { |box| box.param_key.to_s == key }
    end

    # Rank by how much of the name the needle accounts for, the same instinct
    # TalentContext#best_contained uses: "tent" is most of "Tent" and a fifth of
    # "Tent Stakes And Guylines", and the shorter name is the one that's ABOUT
    # the thing you said.
    def rank(boxes, needle)
      boxes.sort_by { |box| -(needle.length.to_f / box.name.to_s.length) }
    end

    def nearest(pool, needle)
      return nil if needle.length < FUZZY_FLOOR

      allowed = [(needle.length * FUZZY_TOLERANCE).round, 1].max
      scored = pool.map { |box| [box, distance(box.name.to_s.downcase, needle.downcase)] }
      best, gap = scored.min_by(&:last)
      best if gap && gap <= allowed
    end

    def distance(a, b)
      Familiar::TalentContext.levenshtein(a, b)
    end

    # ---- searching ----

    # `query` is a name fragment; `inside` narrows to one container's whole
    # subtree. With no query at all, `inside` reads as "what's in here" and the
    # answer is that container's direct contents rather than everything under
    # it - "what's in the garage" wants the shelves, not 60 screws.
    def search(user:, query: nil, inside: nil, limit: LIMIT)
      root      = top_level?(inside)
      container = (resolve!(user, inside, verb: "look in", arg: :inside) if inside.present? && !root)
      scope     = all_for(user)
      scope     = scope.within(container.param_key) if container

      if query.blank?
        raise "say what to look for" if container.nil? && !root

        items = root ? roots(user) : container.contents_for(user).to_a
        return {
          items:     items.first(limit),
          total:     items.length,
          container: container,
          root:      (true if root),
          counts:    (totals(user) if root),
        }.compact
      end

      # Name, notes and description - the THING - and deliberately not
      # `hierarchy`, even though the Inventory app's own search includes it.
      # The path is a run of words from every ancestor, so a one-word query
      # matches every item under any box whose name happens to contain it:
      # searching the battery drawer for "a" came back with the C cells,
      # because they sit under "Basement". Where to look is what `inside` is
      # for, and the path is on every row of the answer either way.
      needle = "%#{query.to_s.strip.downcase}%"
      scope  = scope.where(
        "LOWER(name) LIKE :q OR LOWER(COALESCE(notes, '')) LIKE :q OR " \
        "LOWER(COALESCE(description, '')) LIKE :q",
        q: needle,
      )
      items = rank(scope.to_a, query.to_s.strip)

      { items: items.first(limit), total: items.length, container: container }
    end

    # "What have I got" - the top of the tree, and the figures for the whole of
    # it. There was no name for the root: `inside` took a box and nothing else,
    # so a question about the inventory ITSELF ("what are my top level boxes",
    # "how much is in there") raised "say what to look for" and there was no
    # second thing to try. TOP_LEVEL_WORDS was already the vocabulary for it,
    # wired only into moving something OUT of a box.
    def top_level?(inside)
      TOP_LEVEL_WORDS.include?(inside.to_s.strip.downcase.delete_prefix("the "))
    end

    def roots(user)
      all_for(user).where(parent_key: nil).ordered.to_a
    end

    # A box and an item are the same row - `empty` is the whole difference (see
    # the note at the top) - so this is the one place that reads it as a count
    # of two kinds of thing rather than a flag on one.
    def totals(user)
      by_empty = user.inventory_boxes.group(:empty).count
      { boxes: by_empty[false].to_i, items: by_empty[true].to_i }
    end

    # ---- photos ----

    # Attachments the models and the browser can all read, on one message.
    def images_on(message)
      return [] if message.nil? || !message.files.attached?

      message.files.select { |file| ImageNormalizer::PASSTHROUGH_TYPES.include?(file.content_type.to_s) }
    end

    # A photo moving between a chat message and a box gets its own COPY of the
    # bytes rather than a second attachment on the same blob. ActiveStorage
    # purges a blob when the last thing pointing at it goes, and both ends
    # delete on their own schedule - clearing an old thread would otherwise
    # take the photo off the box, and removing the box would blank the picture
    # out of the conversation it arrived in.
    def copy_blob(blob)
      ::ActiveStorage::Blob.create_and_upload!(
        io:           StringIO.new(blob.download),
        filename:     blob.filename.to_s,
        content_type: blob.content_type,
      )
    end

    # Puts the box's photos in front of them, as a real message in the thread.
    #
    # Deliberately NOT through Familiar::CompanionDelivery: that pushes to their
    # phone, which is right for a doorbell frame arriving unasked and wrong for
    # a picture they asked to see one second ago in the thread they're looking
    # at. Same row shape, same broadcast, no buzz.
    def post_photos!(conversation:, user:, box:, images:)
      message = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        body:         "#{box.name} — #{path_of(box)}",
        metadata:     { "kind" => "familiar", "source" => "inventory", "box_key" => box.param_key },
        delivered_at: Time.current,
      )
      images.each { |image| message.files.attach(copy_blob(image.file.blob)) }
      Familiar::ActivityChip.broadcast(user, message)
      message
    end

    # ---- naming ----

    def handle(box)
      "##{box.param_key}"
    end

    # Where the thing IS, which is the whole question most of the time. A box
    # at the top level isn't inside anything, and saying so plainly beats an
    # empty string that reads like a missing answer.
    def location_of(box)
      trail = Array(box.hierarchy_data).map { |crumb| crumb[:name] || crumb["name"] }.compact
      trail.any? ? trail.join(" > ") : "the top level"
    end

    # The same, saying whose inventory it is when it's one shared with them.
    def place_for(user, box)
      return location_of(box) if box.user_id == user.id

      "#{location_of(box)} (#{box.user.first_name}'s inventory)"
    end

    # The box's OWN full path, which is where a thing filed into it ends up.
    # `hierarchy` is maintained on save and already ends with the box's name;
    # a top-level box has none yet, and its name is the whole path.
    def path_of(box)
      box.hierarchy.presence || box.name.to_s
    end

    def rows(user, boxes)
      boxes = Array(boxes)
      held  = child_counts(user, boxes)
      boxes.map { |box| row(user, box, held: held[box.param_key].to_i) }
    end

    # One query for a whole page of results instead of one per container. Only
    # what this person can see is counted.
    def child_counts(user, boxes)
      keys = boxes.reject(&:empty).map(&:param_key)
      return {} if keys.empty?

      user.inventory_boxes.where(parent_key: keys).group(:parent_key).count
    end

    def row(user, box, held:)
      parts = [handle(box), box.name.to_s, "in #{place_for(user, box)}"]
      parts << "holds #{held} #{"thing".pluralize(held)}" unless box.empty? || held.zero?
      parts << "view only" unless box.editable_by?(user)
      parts << "shared with: #{box.shared_with_for(user).downcase}" if box.sharing_mark_for(user)
      parts << box.notes.to_s.squish if box.notes.present?
      parts << "#{box.images.size} #{"photo".pluralize(box.images.size)}" if box.images.any?
      parts.join(" · ")
    end
  end
end
