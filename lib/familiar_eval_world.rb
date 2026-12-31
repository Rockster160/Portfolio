# The world the eval probes are asked about, built once and taken back down.
#
# Half the probes ask about something that has to already exist: you can't test
# "rename the recycling chore" against a household with no recycling chore, and
# a miss there says nothing about whether the model can find `edit_chore`.
# Those probes carry a `needs:` so their failures are reported apart from the
# rest, and until now that was the whole answer — a third of the sweep was
# permanently unanswerable.
#
# So: build the lot, run everything against it, put it back.
#
# WHAT THIS WRITES TO. The eval runs against the acting person's real
# development database, because that's where their household, their lists and
# their spells are, and a probe answered against an empty database isn't
# answering the question. That means this really does create a chore called
# "Take out the recycling" in the same table as their own.
#
# Three things keep that honest:
#
#   1. It refuses to run anywhere but development and test.
#   2. Every record is written to a manifest on disk as it's created, by class
#      and id, before the next one is built. Teardown reads the manifest, so a
#      run that dies halfway — or gets killed — leaves an exact list of what to
#      remove rather than a pattern to guess with.
#   3. `FamiliarEvalWorld.sweep!` removes whatever a previous run left behind, and
#      `bx rails familiar:eval_world_clear` is that from the outside.
#
# What it deliberately does NOT fake: the printer being reachable, and a
# proposal in the thread for `dispel` to reverse. Both are live state rather than
# rows, and a stand-in for either would be testing the stand-in.
class FamiliarEvalWorld
  DIR = "tmp/familiar_eval".freeze

  # Must match the thread lib/tasks/familiar_eval.rake speaks in, or anything
  # seeded per-conversation is invisible to the turn that asks about it.
  EVAL_THREAD = "Eval · Byte".freeze

  # The smallest thing ImageNormalizer and every downstream reader accept as
  # a JPEG: a real one-pixel image rather than a few magic bytes, so the photo
  # probes are exercising storage rather than a string that starts with 0xFFD8.
  EVAL_JPEG = Base64.decode64(
    "/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a" \
    "HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAA" \
    "AAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AKp//2Q==",
  ).freeze

  # The list "my todo list" means, whatever they've called it: Todo, To-do, To Do.
  TODO_RX = /\Ato[\s-]?do\z/i

  class << self
    # The Closet inside the Yoga Room, by that path rather than by name: a house
    # has more than one closet.
    def yoga_closet(user)
      room = Box.where(user: user).detect { |box| box.name.to_s.casecmp?("Yoga Room") }
      return nil if room.nil?

      Box.where(user: user, parent_key: room.param_key).detect { |box| box.name.to_s.casecmp?("Closet") }
    end

    def build!(user)
      unless Rails.env.local?
        raise "the eval world writes real records - development or test only"
      end

      sweep!
      new(user).tap(&:build!)
    end

    # Shares FAMILIAR_EVAL_DIR with the report, so a spec driving the harness
    # can't sweep the manifest a real run is holding.
    def manifest_path
      Rails.root.join(ENV["FAMILIAR_EVAL_DIR"].presence || DIR, "world.json")
    end

    # Whatever a previous run left behind. Safe to call when there's nothing.
    def sweep!
      path = manifest_path
      return 0 unless path.exist?

      rows = JSON.parse(path.read) rescue []
      gone = destroy_rows(rows)
      path.delete
      gone
    end

    # Reverse order, so a child is never orphaned by its parent going first.
    # Each destroy is independently rescued: one row that has already been
    # removed by hand must not strand the fifty after it.
    def destroy_rows(rows)
      rows.reverse.count { |row| destroy_row(row) }
    end

    def destroy_row(row)
      klass, id = row.values_at("class", "id")
      return false if klass.blank?

      if klass == "AmazonOrder"
        # Not a record: a row in a cached list, identified by the (order_id,
        # item_id) pair its own `destroy` matches on. `id` is not a method it
        # has, which is why nothing this ever added was being taken away again.
        order = AmazonOrder.all.find { |o| o.item_id.to_s == id.to_s }
        return false if order.nil?

        order.destroy
        AmazonOrder.commit! if AmazonOrder.respond_to?(:commit!)
      else
        # By the model's PRIMARY KEY, which is not always the `id` column: Box
        # keys on `param_key` and also HAS an `id` column, so `find_by(id:)`
        # compares the text handle the manifest recorded against a bigint,
        # finds nothing, and leaves the box standing in their real inventory.
        model  = klass.constantize
        record = model.find_by(model.primary_key => id)
        return false if record.nil?

        # A blob's `destroy` drops the row and leaves its file in storage;
        # `purge` takes both. An instance goes through its engine, which takes
        # its scheduled wake-up with it.
        if record.is_a?(ActiveStorage::Blob)
          record.purge
        elsif record.is_a?(Instance)
          Enchantments::Engine.new(record).destroy!
        else
          record.destroy!
        end
      end
      true
    rescue StandardError => e
      warn "[eval world] couldn't remove #{row["class"]}##{row["id"]}: #{e.class}: #{e.message}"
      false
    end
  end

  attr_reader :user, :made, :reused

  # A plan id no reply will ever have: real ones are `p` and a message id.
  EVAL_PLAN_ID = "p900000001".freeze

  # Pet as the plan for her lays it out: the archetype holds what any dog
  # would have, and only what reads another instance is Whisper's own.
  PET = {
    traits:       [
      { name: "nap_length", type: "duration", default: "2h" },
      { name: "nap_gap", type: "duration", default: "1h30m" },
      { name: "nap_times", type: "schedule", default: "12:00 17:00 22:00" },
      { name: "meal_times", type: "schedule", default: "09:00 19:00" },
      { name: "fed_gap", type: "duration", default: "3h" },
      { name: "potty_every", type: "duration", default: "2h" },
      { name: "quiet_until", type: "date" },
      { name: "quiet_length", type: "duration", default: "30m" },
    ],
    enchantments: [
      { name: "sleep", forms: %w[awake napping overnight] },
      { name: "yard", forms: %w[inside outside] },
      { name: "place", forms: %w[home gone] },
      { name: "food", forms: %w[fed hungry] },
      { name: "volume", forms: %w[normal quiet] },
    ],
    shifts:       [
      {
        name:     "nap_toggle",
        cooldown: "15s",
        routes:   [
          { from: "awake", to: "napping" },
          { from: "napping", to: "awake" },
          { from: "overnight", to: "awake" },
        ],
      },
      { name: "nap_hold", routes: [{ from: "awake", to: "overnight" }, { from: "napping", to: "overnight" }] },
      { name: "nap", routes: [{ from: "awake", to: "napping" }] },
      { name: "bedtime", routes: [{ from: "awake", to: "overnight" }, { from: "napping", to: "overnight" }] },
      { name: "wake_up", routes: [{ from: "napping", to: "awake" }, { from: "overnight", to: "awake" }] },
      { name: "go_out", routes: [{ from: "inside", to: "outside" }] },
      { name: "come_in", routes: [{ from: "outside", to: "inside" }] },
      { name: "door", routes: [{ from: "inside", to: "outside" }, { from: "outside", to: "inside" }] },
      {
        name:   "leave",
        routes: [
          { from: "home", to: "gone" },
          { from: "napping", to: "awake" },
          { from: "overnight", to: "awake" },
        ],
      },
      { name: "come_home", routes: [{ from: "gone", to: "home" }] },
      { name: "get_hungry", routes: [{ from: "fed", to: "hungry" }] },
      { name: "fed", routes: [{ from: "hungry", to: "fed" }, { from: "fed", to: "fed" }] },
      { name: "quiet", routes: [{ from: "normal", to: "quiet" }, { from: "quiet", to: "quiet" }] },
      { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
    ],
    signs:        [
      { name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] },
      { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
      { name: "settled", parts: [{ sign: "around", held: "2m" }, { is: "normal" }] },
      { name: "wants_food", parts: [{ is: "hungry" }, { sign: "around" }] },
    ],
    timers:       [
      { name: "nap_due", while: "awake", at: { from: "nap_times", gap: "nap_gap" }, only_when: "settled" },
      { name: "nap_ring", while: "awake", at: { from: "nap_due" }, every: "5m", only_when: "settled" },
      { name: "free_fae", while: "napping", at: { amount: "5m" } },
      { name: "wake", while: "napping", at: { amount: "nap_length" } },
      { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
      { name: "wake_ring", while: "napping", at: { from: "wake" }, every: "5m", only_when: "normal" },
      { name: "potty", while: "inside", at: { amount: "potty_every" }, only_when: "settled" },
      {
        name:  "get_hungry_at",
        while: "fed",
        send:  "get_hungry",
        at:    { from: "meal_times", gap: "fed_gap" },
      },
      {
        name:      "hungry_alarm",
        while:     "wants_food",
        at:        { amount: "45m" },
        every:     "45m",
        only_when: "normal",
      },
      {
        name:  "quiet_ends",
        while: "quiet",
        send:  "unquiet",
        at:    { from: "quiet_until", fallback: { amount: "quiet_length" } },
      },
    ],
  }.freeze

  # What reads the Kennel and the LaundryGate is hers rather than every dog's.
  WHISPER = {
    signs:  [
      { name: "roaming", parts: [{ sign: "around" }, { instance: "Kennel", is: "open" }] },
      { name: "loose", parts: [{ sign: "roaming" }, { instance: "LaundryGate", is: "open" }] },
      { name: "kenneled", parts: [{ sign: "around" }, { instance: "Kennel", is: "closed" }] },
    ],
    timers: [
      { name: "gate_chime", while: "loose", at: { amount: "5m" }, every: "5m" },
      { name: "kennel_alarm", while: "kenneled", at: { amount: "4h" }, every: "15m", only_when: "normal" },
    ],
  }.freeze

  def initialize(user)
    @user   = user
    @made   = []
    @reused = []
  end

  def build!
    chores!
    lists!
    events!
    reminders!
    plan!
    agenda!
    ideas!
    kept_episode!
    glossary!
    rituals!
    links!
    deliveries!
    spells!
    enchantments!
    summonses!
    inventory!
    photos!
    job_hunt!
    mail!
    sent_mail!
    contacts!
    kitchen!
    phone!
    workout_plan!
    menu!
    self
  end

  # Day 1 has to be open for "done with day 1" to have a right answer.
  def workout_plan!
    found = TrainerPlan.boards(user).find { |board| !TrainerPlan.new(board).day(1).done? }
    reuse(found) {
      QuestBoard.create!(user: user, name: "Calisthenics", kind: :trainer, data: {
        updatedAt: 1,
        workouts:  [{ id: "a", name: "Full-body calisthenics", minutes: 20, exercises: [] }],
        plan:      {
          sections: [{ id: "p1", name: "Week 1", days: [{ id: "d1", workout: "a" }, { id: "d2", workout: "a" }] }],
          done:     {},
        },
      }.deep_stringify_keys)
    }
  end

  def teardown!
    self.class.destroy_rows(made.map(&:stringify_keys)).tap { manifest_path.delete if manifest_path.exist? }
  end

  # What got built, for the run header — a sweep that reports "0/24 preconditions
  # met" because the world silently failed to build is worse than one that says
  # which half is missing.
  def summary
    counts = made.group_by { |row| row[:class] }.transform_values(&:length).sort.map { |k, n| "#{k} x#{n}" }
    counts << "reused #{reused.length} of theirs" if reused.any?
    counts
  end

  private

  # Anything the person ALREADY has is used as it stands, and never tracked:
  # teardown must not remove a chore that was theirs before the run started.
  #
  # This is not only about the unique index that "bakkie" hit. A second "Take
  # out the recycling" standing beside their real one doesn't make "rename the
  # recycling chore" more answerable — it makes it AMBIGUOUS, and then a miss
  # gets read as a description problem when the description was fine and the
  # question had two right answers. The eval runs against their real database
  # precisely so the records are the ones they'd actually be talking about;
  # duplicating them throws that away.
  #
  # Callers look up what's there with a FRESH query rather than through
  # `user.rituals`, because a has_many proxy caches the moment it's read
  # and `User.me` is memoized process-wide. Off a cached association the second
  # build of a run can't see the first build's rows, and that surfaces as a
  # unique-index violation partway through rather than as a duplicate.
  def reuse(found)
    return track(yield) if found.nil?

    @reused << found
    found
  end

  # Recorded BEFORE the next record is built, so a crash between two writes
  # still leaves the first one on the list.
  def track(record)
    @made << { class: record.class.name, id: record.id }
    manifest_path.dirname.mkpath
    manifest_path.write(JSON.pretty_generate(@made.map(&:stringify_keys)))
    record
  end

  def manifest_path
    @manifest_path ||= self.class.manifest_path
  end

  # An application to hang a beat on, and one piece of mail about it.
  #
  # A made-up company rather than a reused one on purpose, and it is the
  # exception to `reuse` preferring what they already have: Rocco has fifteen
  # live applications, so "log that they emailed back" against any of them is
  # ambiguous by construction, and a miss would read as a description problem
  # when the question simply had fifteen right answers. "Halloway Systems"
  # matches nothing real, so the probe has exactly one answer.
  #
  # The email is stamped as though Emails::JobTriage had already judged it,
  # because that is the state the talent is reached from - `recent_mail` in the
  # job_search context section reads `job_triage`, and without the stamp the
  # message is invisible and `email_id` has nothing to name.
  def job_hunt!
    job = reuse(JobApplication.where(user: user).detect { |j| j.company.to_s.match?(/halloway/i) }) {
      JobApplication.create!(
        user:    user,
        company: "Halloway Systems",
        role:    "Senior Software Engineer",
        status:  :active,
        color:   JobApplication::COLORS.first,
      )
    }

    # A SECOND company, carrying two roles, because one company can hold several
    # applications and the resolver has to tell them apart. Deliberately not a
    # second Halloway row: every other job probe says "Halloway Systems" and
    # nothing else, and a second one there would make all of them ambiguous by
    # construction - a miss would then read as a description problem when the
    # question simply had two right answers.
    [
      "Staff Data Engineer",
      "Senior Backend Engineer",
    ].each { |role|
      reuse(
        JobApplication.where(user: user).detect { |j|
          j.company.to_s.match?(/vantrice/i) && j.role == role
        },
      ) {
        JobApplication.create!(
          user:    user,
          company: "Vantrice Labs",
          role:    role,
          status:  :active,
          color:   JobApplication::COLORS.last,
        )
      }
    }

    reuse(Email.where(user: user).detect { |e| e.subject.to_s.match?(/halloway/i) }) {
      Email.create!(
        user:               user,
        mail_id:            "familiar-eval-halloway-#{job.id}",
        timestamp:          2.days.ago,
        direction:          :inbound,
        inbound_mailboxes:  [{ name: nil, address: "rocco@ardesian.com" }],
        outbound_mailboxes: [{ name: "Priya Raman", address: "priya@halloway.example" }],
        subject:            "Halloway Systems - next steps on your application",
        blurb:              "Thanks for applying. We'd like to set up a first call.",
        job_triage:         {
          job:      true,
          kind:     "application status",
          company:  "Halloway Systems",
          headline: "Halloway Systems wants to book a first call.",
          at:       2.days.ago.iso8601,
        },
      )
    }
  end

  # One ordinary message to search for, archived the way most mail is once
  # it's been read, so a search that only looks in the inbox misses it.
  def mail!
    reuse(Email.where(user: user).where("outbound_mailboxes::text ILIKE ?", "%brightwater%").first) {
      Email.create!(
        user:               user,
        mail_id:            "familiar-eval-vet-mail",
        timestamp:          3.days.ago,
        archived_at:        2.days.ago,
        direction:          :inbound,
        inbound_mailboxes:  [{ name: nil, address: "rocco@ardesian.com" }],
        outbound_mailboxes: [{ name: "Brightwater Animal Clinic", address: "front@brightwater.example" }],
        subject:            "Re: Pickles' bloodwork",
        blurb:              "Hi! Pickles' bloodwork came back and everything looks normal.",
      )
    }
  end

  # A calendar welcome the app sent that bounced, for "did Mara get the
  # invite?". A made-up address, so the question has exactly one answer.
  # Skipped where the table hasn't been migrated into this database yet.
  def sent_mail!
    return unless MailDelivery.table_exists?

    found = MailDelivery.where(user: user).where("? = ANY(to_addresses)", "mara@meadowlark.example").first
    reuse(found) {
      MailDelivery.create!(
        user:         user,
        kind:         :calendar_invite,
        state:        :bounced,
        from_address: "contact@ardesian.com",
        to_addresses: ["mara@meadowlark.example"],
        subject:      "Rocco added you to the Garden calendar",
        message_id:   "familiar-eval-sent-mail@ardesian.com",
        sent_at:      1.day.ago,
        events:       [
          { "state" => "sent", "at" => 1.day.ago.iso8601(3) },
          {
            "state"  => "bounced",
            "at"     => 1.day.ago.iso8601(3),
            "detail" => "Permanent bounce · General · 550 5.1.1 mailbox does not exist",
          },
        ],
      )
    }
  end

  # A recipe and a kitchen to send it to, for "send the lasagna recipe to the
  # kitchen". Without a kitchen page the talent rightly refuses, which would
  # read as a miss.
  def kitchen!
    reuse(Recipe.where(user: user).detect { |recipe| recipe.title.to_s.match?(/lasagna/i) }) {
      Recipe.create!(
        user:         user,
        title:        "Lasagna",
        ingredients:  "Noodles\nRicotta\nMarinara",
        instructions: "Layer, then bake.",
      )
    }
    reuse(TimerPage.where(user: user, slug: KitchenBoard::PAGE_SLUG).first) {
      KitchenBoard.new(user).page
    }
  end

  # A phone to ping. Its token is made up, and development never sends a push.
  def phone!
    reuse(LocatePing.devices(user, :phone).first) {
      AppDevice.issue!(
        user,
        name:        "Eval iPhone",
        platform:    :ios,
        apns_token:  "eval-#{SecureRandom.hex(8)}",
        permissions: { push: :granted },
      ).first
    }
  end

  # A Salmon entrée with a group of sides, for "what's for dinner" and
  # "roll something else". Sides already on the menu are used as they are.
  def menu!
    owner = Menu.owner(user)
    side = ->(name) {
      reuse(MenuDish.where(user: owner).where("LOWER(name) = ?", name.downcase).first) {
        MenuDish.create!(user: owner, name: name, course: :side, effort: 1)
      }
    }
    reuse(MenuDish.where(user: owner, course: :entree).where("name ILIKE ?", "%salmon%").first) {
      sides = [side.call("Pilaf"), side.call("Veggies")]
      MenuDish.create!(
        user:        owner,
        name:        "Salmon",
        course:      :entree,
        meals:       %w[dinner],
        effort:      2,
        side_groups: [sides.map(&:id)],
      )
    }
  end

  # A person with an address saved on them, for "what's Carlos' address?", and
  # one with notes, for "any allergies I should know about?".
  def contacts!
    contact = reuse(Contact.where(user: user).where("name ILIKE ?", "carlos").first) {
      Contact.create!(user: user, name: "Carlos")
    }
    reuse(Address.where(contact: contact).first) {
      Address.create!(user: user, contact: contact, street: "2848 W 7500 S, West Jordan, UT", primary: true)
    }
    reuse(Contact.where(user: user).where("name ILIKE ?", "priya").first) {
      Contact.create!(user: user, name: "Priya", notes: "Allergic to shellfish")
    }
    return if Familiar::EventPeople.find(user, "Mara")

    # Someone with an account of her own, who can be asked to an event.
    mara = track(User.create!(username: "eval_mara", role: :guest, password: SecureRandom.hex(16)))
    track(Contact.create!(user: user, name: "Mara", friend: mara))
  end

  def household
    @household ||= user.chore_household
  end

  def chores!
    return if household.nil?

    live = household.chores.active.to_a
    @recycling = reuse(live.detect { |chore| chore.name.match?(/recycl/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "Take out the recycling",
        reward_pebbles: 2, recurrence: { freq: :weekly, by_day: %w[tue] }
      )
    }
    @water = reuse(live.detect { |chore| chore.name.match?(/water/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "Drink Water",
        reward_pebbles: 1, recurrence: { freq: :daily }
      )
    }
    @trash_cans = reuse(live.detect { |chore| chore.name.match?(/take trash cans out/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "Take trash cans out",
        reward_pebbles: 2, recurrence: { freq: :weekly, by_day: %w[tue] }
      )
    }
    @claws = reuse(live.detect { |chore| chore.name.match?(/nail|claw/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "Trim Kitty Nails",
        reward_pebbles: 3, recurrence: { freq: :relative, unit: :week, interval: 2 }
      )
    }
    # A chore named for a game, so a thing done IN the game has a chore beside it
    # that only shares the subject.
    @game = reuse(live.detect { |chore| chore.name.match?(/acnh|animal crossing/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "ACNH Chores",
        reward_pebbles: 1, recurrence: { freq: :daily }
      )
    }
    # A chore that shares its subject with a workout, so logging one has a
    # chore beside it that it isn't.
    @exercise = reuse(live.detect { |chore| chore.name.match?(/\Aexercise\z/i) }) {
      Chore.create!(
        created_by_user: user, chore_household: household, name: "Exercise",
        reward_pebbles: 2, recurrence: { freq: :daily }
      )
    }
    completion!(@water)
    completion!(@recycling)
  end

  # `edit_chore_completion` and `remove_chore_completion` both need a landed
  # completion to talk about, and they are the two most often confused with
  # logging a fresh one. Theirs counts: a second one today would be a second
  # thing "that water you just marked" could mean.
  def completion!(chore)
    day = user.perceived_today
    reuse(ChoreCompletion.find_by(chore: chore, user: user, day_key: day)) {
      ChoreCompletion.create!(chore: chore, user: user, completed_at: 2.hours.ago, day_key: day)
    }
  end

  # A list belongs to people through UserList, so a NEW one needs both rows.
  # Matched on "grocer" rather than an exact name because theirs is as likely
  # to be called Grocery as Groceries, and a second list either way is the
  # ambiguity this whole file is trying not to introduce.
  def lists!
    list = user.lists.reload.detect { |l| l.name.match?(/grocer/i) }
    if list.nil?
      list = track(List.create!(name: "Groceries"))
      track(UserList.create!(user: user, list: list, is_owner: true))
    else
      @reused << list
    end

    reuse(list.list_items.detect { |item| item.name.match?(/oat milk/i) }) {
      ListItem.create!(list: list, name: "Oat milk")
    }

    # A lookout on "added to the Grocery list in <section>" needs a section to
    # name. An attunement pointing at a section that doesn't exist is refused
    # before it saves, so without this the probe fails on the wrong thing.
    reuse(list.sections.detect { |section| section.name.match?(/costco/i) }) {
      Section.create!(list: list, name: "Costco")
    }

    # Somewhere for "add those to Before Bed every night at 9" to land.
    unless user.lists.reload.any? { |l| l.name.match?(/before bed/i) }
      bed = track(List.create!(name: "Before Bed"))
      track(UserList.create!(user: user, list: bed, is_owner: true))
    end

    skills!
    builders!
    todo!
  end

  # The names of boxes still to be filed, on their Todo list, for "file
  # everything on my todo list into the Yoga Room closet". More than MAX_ROUNDS
  # of them, which is what a bulk filing has to get past.
  def todo!
    todo = user.lists.reload.detect { |l| l.name.to_s.match?(TODO_RX) }
    if todo.nil?
      todo = track(List.create!(name: "Todo"))
      track(UserList.create!(user: user, list: todo, is_owner: true))
    else
      @reused << todo
    end

    [
      "Airplant Making Supplies",
      "Scrapbooks",
      "Birthday Wrapping",
      "Camera Supplies",
      "Paint Supplies",
      "Pouch Crafting Supplies",
      "Winter Clothes",
      "Holiday Tree Decorations",
    ].each { |name|
      reuse(todo.list_items.detect { |item| item.name.casecmp?(name) }) {
        ListItem.create!(list: todo, name: name)
      }
    }
  end

  # A Pantry List Builder with eggs on it, filling the grocery list, and a Meal Builder with a
  # protein shake, under a name of its own because a person's Food builder is usually there. Theirs are used as they stand: a builder's items live in one column, so an
  # item added to a builder that's theirs couldn't be taken back off by the teardown.
  def builders!
    groceries = user.lists.reload.detect { |l| l.name.match?(/grocer/i) }
    reuse(ListBuilder.named(user, "Pantry")) {
      ListBuilder.create!(
        user:  user,
        list:  groceries,
        name:  "Pantry",
        items: [{ name: "Eggs", img: "", stock: 4 }, { name: "Frozen Salmon", img: "", stock: 6 }],
      )
    }
    reuse(MealBuilder.where(user: user).detect { |b| b.items.any? { |i| i[:name].to_s.match?(/protein shake/i) } }) {
      MealBuilder.create!(
        user:  user,
        name:  "Shakes",
        items: [{ category: "Drink", name: "Protein Shake", cal: 160, img: "", tag: "" }],
      )
    }
  end

  # Something to pick from for "one of the skills on my skill list". Theirs is
  # used as it stands when it has anything on it.
  def skills!
    skills = user.lists.reload.detect { |l| l.name.match?(/skill/i) }
    return @reused << skills if skills&.list_items&.any?

    if skills.nil?
      skills = track(List.create!(name: "Skills"))
      track(UserList.create!(user: user, list: skills, is_owner: true))
    end
    ["Juggling", "Lock picking"].each { |name| track(ListItem.create!(list: skills, name: name)) }
  end

  # Anchored to THEIR morning rather than "four hours ago". A run at 9pm put
  # these in the late afternoon, and the probe that says "I logged a Strawberry
  # Celsius by accident this morning" then correctly found nothing that
  # matched — a probe failing on the wording of its own seed.
  def events!
    { "Strawberry Celsius" => 0, "Sandwich" => 30 }.each { |name, offset|
      # A wide reuse window on purpose: a SECOND Strawberry Celsius makes "get
      # rid of the one I logged by accident" a question rather than an action,
      # and "I found two of them, which one?" is the right answer to a mess the
      # seed made.
      since  = [morning, 12.hours.ago].min
      recent = user.action_events.where(name: name).where(timestamp: since..).first
      reuse(recent) { ActionEvent.create!(user: user, name: name, timestamp: morning + offset.minutes) }
    }
  end

  # 9am their time, or an hour ago if 9am hasn't happened yet.
  def morning
    @morning ||= (
      zone  = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone
      local = Time.current.in_time_zone(zone)
      [local.change(hour: 9), local - 1.hour].min
    )
  end

  def reminders!
    convo = conversation
    return if convo.nil?

    # Reused only when it's already in THIS thread. `upcoming_reminders` is
    # conversation-scoped, so one of theirs sitting in another thread is
    # invisible here — and reusing it means the probe asks Familiar about
    # something it has no way to see, which reads as a description failure and
    # isn't one. Three probes failed exactly that way, twice.
    #
    # And when the wording exists in ANOTHER thread, nothing is built at all.
    # Adding a second "the vet appointment" gives the context one reminder and
    # the talent's fuzzy match two, so a perfectly correct "two vet reminders
    # match, which one do you want gone?" gets scored as a miss. Better to
    # leave it, and let the precondition say the thread has none.
    mine = FamiliarReminder.pending.where(user: user).to_a
    {
      /tomato/i     => "water the tomatoes",
      /vet/i        => "the vet appointment",
      /flower bed/i => "water the front flower bed",
    }.each { |rx, body|
      matching = mine.select { |r| r.body.to_s.match?(rx) }
      here     = matching.detect { |r| r.conversation_id == convo.id }
      next @reused << here if here
      next if matching.any?

      track(FamiliarReminder.create!(user: user, conversation: convo, body: body, fire_at: 6.hours.from_now))
    }
  end

  # Two reminders one request made, so "push the garage stuff back an hour"
  # has a plan to find. Both in the eval thread for the same reason the
  # reminders above are: context only shows this thread's.
  def plan!
    convo = conversation
    return if convo.nil?

    found = FamiliarReminder.pending.where(user: user, conversation_id: convo.id).detect { |r| r.body.to_s.match?(/garage is shut/i) }
    reuse(found) {
      track(FamiliarReminder.create!(user: user, conversation: convo, body: "Lock the back door", fire_at: 5.hours.from_now, plan_id: EVAL_PLAN_ID))
      FamiliarReminder.create!(user: user, conversation: convo, body: "Check the garage is shut", fire_at: 5.hours.from_now + 15.minutes, plan_id: EVAL_PLAN_ID)
    }
  end

  def agenda!
    agenda = user.agendas.first
    return if agenda.nil?

    upcoming = agenda.agenda_items.where(start_at: Time.current..2.weeks.from_now).to_a
    reuse(upcoming.detect { |item| item.name.to_s.match?(/dentist/i) }) {
      AgendaItem.create!(
        agenda: agenda, kind: :event, name: "Dentist",
        start_at: 1.day.from_now.change(hour: 15), end_at: 1.day.from_now.change(hour: 16)
      )
    }

    # Carries a LOCATION, and a wrong-ish one, so a correcting turn has
    # something real to move and the relay that rides on it has a place to
    # name. Prod 5057 is the probe.
    reuse(upcoming.detect { |item| item.name.to_s.match?(/family party/i) }) {
      AgendaItem.create!(
        agenda: agenda, kind: :event, name: "Family Party and TG Point",
        location: "Nyjah's Gifts",
        start_at: 3.days.from_now.change(hour: 10), end_at: 3.days.from_now.change(hour: 12)
      )
    }

    # Carries a real DRIVE TIME, which is what `leave_at` works back from. The
    # travel hash is written here rather than left to the chain service: that
    # would want a Google round-trip, and a probe about "leave at 4" only needs
    # the number to exist. 31 minutes, as agenda_items 1069 had.
    reuse(upcoming.detect { |item| item.name.to_s.match?(/orchard/i) }) {
      AgendaItem.create!(
        agenda: agenda, kind: :event, name: "Orchard for shakes",
        location: "Rowley's Red Barn", arrive_early_minutes: 0,
        start_at: 2.days.from_now.change(hour: 17), end_at: 2.days.from_now.change(hour: 18),
        # BOTH legs. The way out is what `leave_at` works back from; the way
        # HOME is what somebody schedules the next thing behind, and it had no
        # reader outside the renderer until prod 5266 asked for it.
        metadata: {
          "travel" => {
            "travel_seconds"      => 1860,
            "travel_minutes"      => 31,
            "post_travel_seconds" => 1860,
            "post_travel_minutes" => 31,
          },
        }
      )
    }

    # Something to MOVE, sitting on a date nobody is going to name. Prod 5333
    # asked to move it "to the 14th" and the only date in that sentence is the
    # destination, so the day it is currently on has to be a different one or
    # the probe can't tell a right hint from a wrong one.
    reuse(upcoming.detect { |item| item.name.to_s.match?(/plunge/i) }) {
      on = [4.days.from_now, 5.days.from_now].detect { |t| t.to_date.day != 14 }
      AgendaItem.create!(
        agenda: agenda, kind: :event, name: "Plunge with Wil",
        start_at: on.change(hour: 15), end_at: on.change(hour: 17)
      )
    }

    # Two of the same thing in one month, for "cancel my eye appointment in
    # May" and then "both of them". The month is in the sentence, so it is the
    # coming May whatever day the eval runs on. Any already on their calendars
    # count toward the two: a third would make "both" a question.
    zone = ActiveSupport::TimeZone[user.timezone] || Time.zone
    year = Date.current.year + (Date.current.month >= 5 ? 1 : 0)
    may  = zone.local(year, 5, 1)
    eyes = AgendaItem.where(agenda_id: user.agendas.map(&:id), start_at: may..may.end_of_month)
    eyes = eyes.select { |item| item.name.to_s.match?(/eye/i) }
    [12, 26].each_with_index do |day, index|
      on = zone.local(year, 5, day, 10)
      reuse(eyes[index]) {
        AgendaItem.create!(
          agenda:   agenda,
          kind:     :event,
          name:     "Eye appointment",
          start_at: on,
          end_at:   on + 1.hour,
        )
      }
    end

    # A REPEATING one, for the series probes. MATERIALIZE_WINDOW is 30 hours,
    # so most of its occurrences exist only as the rule - which is the whole
    # point of it being here. Its items are `dependent: :destroy`, so the
    # manifest holding the schedule is enough to take the lot back down.
    series = AgendaSchedule.where(agenda_id: agenda.id).to_a
    reuse(series.detect { |sc| sc.name.to_s.match?(/pilaf/i) }) {
      AgendaSchedule.create!(
        agenda: agenda, kind: :event, name: "Kevin's meal & pilaf",
        duration_minutes: 60, starts_on: Date.current, start_time: "18:00",
        recurrence: { "freq" => "weekly", "by_day" => ["mon"] }
      )
    }
  end

  def ideas!
    held = user.lore.kind_stash.status_active.to_a
    reuse(held.detect { |m| m.content.to_s.match?(/greenhouse/i) }) {
      # Filed under `me`, because `move_idea`'s probe asks to move it to `home`
      # and a move to where it already is is a no-op the model is right to
      # decline: "It's already in Home."
      Lore.create!(
        user: user, kind: :stash, status: :active, category: :me,
        content: "Sort out the greenhouse - the glass on the north side needs replacing"
      )
    }
  end

  # An explicit "remember this" about something in the past.
  #
  # It is `kind: :preference` on purpose, and that is the whole point of the
  # probe rather than an oddity: everything written by an explicit remember is
  # filed that way, so it lands in Familiar::Personality#lore_block and is in
  # front of the model on every turn. Prod 5410 asked when an eye issue had
  # started and 5411 said there was no note on it, one second later - no search,
  # no lookup, with the date sitting in the prompt.
  def kept_episode!
    held = user.lore.kind_preference.to_a
    reuse(held.detect { |m| m.content.to_s.match?(/eye issue/i) }) {
      Lore.create!(
        user: user, kind: :preference, status: :active,
        content: "Rocco's eye issue flared up badly on Wednesday 20 August 2026, and the hole was about 6 inches from 6 feet away."
      )
    }
  end

  # The physical inventory: a shelf, a tote on it, and two things in the tote.
  #
  # Built rather than reused, and the names are chosen to be UNAMBIGUOUS in
  # their real tree rather than merely plausible. Theirs already holds two boxes
  # called "Garage", a "Rocco Big Camping Chair" and a "Stove counter tops", and
  # a probe that says "the garage" against two of them is a question with two
  # right answers - which reads as a description failure when it is nothing of
  # the sort. `Familiar::Inventory` refuses an exact tie on purpose, so a probe
  # worded onto one would fail for being correct.
  #
  # The tote carries a photo, because `show_inventory_image` has nothing to
  # reach for without one.
  def inventory!
    # A fresh query every time, never `user.boxes` - see `reuse` above. The
    # association caches on first read and `User.me` is memoized for the life
    # of the process, so a second build in one process resolves these against
    # the FIRST build's rows and hangs the photo off a param_key that is no
    # longer in the table.
    filed = ->(name) { Box.where(user: user).detect { |box| box.name.to_s.casecmp?(name) } }

    shelf = reuse(filed.call("Attic Shelf")) { Box.create!(user: user, name: "Attic Shelf") }
    tote  = reuse(filed.call("Camping Tote")) {
      Box.create!(user: user, name: "Camping Tote", parent_key: shelf.param_key)
    }
    { "Camp Stove" => "the little green one", "Headlamp" => nil }.each { |name, note|
      reuse(filed.call(name)) {
        Box.create!(user: user, name: name, parent_key: tote.param_key, notes: note)
      }
    }

    room = reuse(filed.call("Yoga Room")) { Box.create!(user: user, name: "Yoga Room") }
    reuse(self.class.yoga_closet(user)) {
      Box.create!(user: user, name: "Closet", parent_key: room.param_key)
    }

    return if BoxImage.where(box_key: tote.param_key).any?

    photo = track(BoxImage.create!(user: user, box_key: tote.param_key, caption: "packed for the season"))
    photo.file.attach(
      io: StringIO.new(EVAL_JPEG), filename: "camping-tote.jpg", content_type: "image/jpeg",
    )
  end

  # A described photo, so `find_photo` has something to find.
  #
  # Deliberately NOT the camping tote: that picture is already the subject of
  # the `show_inventory_image` probe, and a second right answer to "the photo of
  # the camping tote" would turn a description problem into an ambiguous
  # question - which then gets read as a miss.
  def photos!
    return if ImageDescription.where(user: user).exists?(["body ILIKE ?", "%router%"])

    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new(EVAL_JPEG), filename: "router-label.jpg", content_type: "image/jpeg",
    )
    track(blob)
    track(
      ImageDescription.create!(
        user:     user,
        blob:     blob,
        body:     "A close-up of the white label on the underside of a router, showing the model number " \
                  "and the default wifi password printed under a barcode.",
        tags:     %w[router label wifi password barcode],
        taken_at: 3.days.ago,
      ),
    )
  end

  def glossary!
    return if household.nil?

    terms = HouseholdGlossaryTerm.where(chore_household: household).to_a
    reuse(terms.detect { |t| t.term.to_s.casecmp?("bakkie") }) {
      HouseholdGlossaryTerm.create!(
        chore_household: household, term: "bakkie", meaning: "a plastic tub, not a truck",
      )
    }
  end

  # Steps have to be RUNNABLE — Ritual validates them against the
  # registry — so this is a real two-step ritual rather than a placeholder.
  def rituals!
    reuse(Ritual.where(user: user).detect { |r| r.name.match?(/wind.?down/i) }) {
      Ritual.create!(
        user: user, name: "Wind-down", description: "The evening one",
        steps: [
          { "talent_name" => "set_font_size", "payload" => { "direction" => "reset" } },
          { "talent_name" => "set_timer", "payload" => { "minutes" => 10, "label" => "wind down" } },
        ]
      )
    }
  end

  def links!
    existing = RecordLink.where(user: user).detect { |link|
      link.source_name.match?(/coffee/i) && link.target_chore?
    }
    reuse(existing) {
      RecordLink.create!(
        user: user, source_kind: :event, source_name: "Coffee",
        target_kind: :chore, target_name: @water&.name || "Drink Water"
      )
    }
  rescue StandardError => e
    warn "[eval world] no record link: #{e.message}"
  end

  # AmazonOrder isn't an ActiveRecord model, so it can't go through `reuse` —
  # same rule by hand: theirs is left alone and only ours goes on the manifest.
  def deliveries!
    return unless Familiar::Deliveries.available?(user)

    today = user.perceived_today
    { "desk" => today + 3, "mattress" => today + 3, "floor lamp" => today }.each { |name, on|
      next if Familiar::Deliveries.find(user, name)

      order = Familiar::Deliveries.add!(user: user, name: name, on: on)
      @made << { class: "AmazonOrder", id: order.item_id }
    }
    manifest_path.write(JSON.pretty_generate(@made.map(&:stringify_keys)))
  rescue StandardError => e
    warn "[eval world] no deliveries: #{e.message}"
  end

  # The house, the printer and the camera, as the shapes the talents actually
  # distinguish: a SIGIL with typed args, and a spell attuned to a bare scope.
  def spells!
    return unless defined?(Spell)

    mine = Spell.where(user: user, familiar_enabled: true, enabled: true).to_a
    # Matched by PATTERN, not by exact name, and this is the difference between
    # a working probe and a broken one. Their house already has a Great Fan and
    # a HASS Fan; adding a third called "Fan" doesn't give "turn the fan to low"
    # something to find, it gives it three things to choose between, and the
    # honest answer becomes a question. Theirs is also the one that would really
    # move air.
    [
      [/whisper sound/i,    "Whisper Sound",    "sigil(sound::String)"],
      [/camera last seen/i, "Camera Last Seen", "sigil(camera::String)"],
      # Prod's opening line: "posts the picture" is what a lookout asked to
      # send the image has to find.
      [
        /camera snapshot/i,
        "Camera Snapshot",
        "sigil(camera::String)",
        "Shows a house camera - posts the picture straight into the thread. Doorbell, driveway, " \
        "backyard, or the 3D printer's webcam.",
      ],
      [/fan/i,              "Great Fan",        "sigil(mode::String)"],
      [/chill|zen/i,        "Chill Mode",       "chill-mode"],
      # A spell attuned to a LIST, which is the shape "that should have fired"
      # is about. Without it the honest answer to prod 5244 really is a feature
      # request, and the probe would be testing the opposite of the lesson.
      [/before bed/i,       "Before Bed Flag",  %(item:list:name::"Before Bed")],
      # Opens the Add Filament form, which is all it does: the form is where the
      # spool's details go, filled from what they said or showed.
      [
        /filament - add/i,
        "Filament - Add",
        "filament-add",
        "Adds a new 3D printer filament spool: opens a form for its name, color, material, " \
        "weight, diameter and print temperature, and can make it the current filament.",
      ],
      # The description is the WHOLE probe here: the sigil has always been
      # able to lock the car and "Lock the car, please" still got "I don't have
      # a Car Lock function wired up" (prod 5272-5273), because the index the
      # model searches said Tesla and never said car. A stand-in carrying the
      # generic "for the eval world" line would pass or fail on nothing. The
      # attunement and description are prod's own, word for word.
      [
        /tesla control/i,
        "Tesla Control",
        "sigil(\"Action\" TAB [#{
          %w[
            start stop toggle_climate unlock_doors lock_doors toggle_doors open_trunk close_trunk
            toggle_trunk pop_frunk vent_windows close_windows toggle_windows honk flash_lights defrost
            defrost_off heat_driver heat_passenger driver_seat_off passenger_seat_off steering_heat_on
            steering_heat_off sentry_on sentry_off open_charge_port close_charge_port start_charging
            stop_charging toggle_charging
          ].map { |action| "\"#{action}\"" }.join(" ")
        }](\"start\"))::Boolean",
        "Runs a basic command on the car (Tesla). `start` turns the cabin climate on to warm or " \
        "cool it - what \"start the car\" and \"warm up the car\" mean - and `stop` turns it off. " \
        "Opens, closes or toggles the trunk (boot); locks, unlocks or toggles the doors; vents, " \
        "closes or toggles the windows; pops the frunk; honks; flashes the lights; turns defrost, " \
        "the seat heaters, the steering wheel heater and sentry mode on or off; opens or closes " \
        "the charge port; and starts, stops or toggles charging. Car, vehicle and Tesla all mean " \
        "this one. A cabin temperature is Tesla Set Temp; a destination is Tesla Navigate.",
      ],
      # Prod's own description, word for word: whether "skip the next nap"
      # finds this is the whole question, and a nap is also a chore.
      [
        /skip nap/i,
        "Whisper Skip Nap",
        "sigil()::String",
        "Skips Whisper's next nap: \"skip her next nap\", \"no nap at 5\", \"let her stay up through " \
        "the next one\". The nap after it stays on the clock, and the answer says when that is. Asked " \
        "while she's napping, it skips the nap after this one.",
      ],
    ].each { |rx, name, attunement, description|
      wanted_sigil = Familiar::Talents.sigil_attunement?(attunement)
      found = mine.detect { |spell|
        next false unless spell.name.to_s.match?(rx)

        Familiar::Talents.sigil_attunement?(spell.attunement) == wanted_sigil
      }
      reuse(found) {
        Spell.create!(
          user: user, name: name, attunement: attunement, familiar_enabled: true, enabled: true,
          description: description.presence || "#{name}, for the eval world"
        )
      }
    }

    command_slot!
  rescue StandardError => e
    warn "[eval world] no spells: #{e.message}"
  end

  # The dog as an instance, and the two enchantments her signs read. Each is
  # looked up by name across the household first: theirs is the one every
  # probe should be about, and a second Whisper would make "is Whisper
  # hungry" a question with two answers. Built after the standalone
  # enchantments, so her `roaming` and `loose` signs find them on her first
  # settle.
  def enchantments!
    return unless defined?(Instance)

    gate = { forms: %w[closed open] }
    instance!("Kennel", archetype!("Kennel", kind: :enchantment, definition: gate))
    instance!("LaundryGate", archetype!("LaundryGate", kind: :enchantment, definition: gate))
    instance!("Whisper", archetype!("Pet", definition: PET), definition: WHISPER)
  rescue StandardError => e
    warn "[eval world] no enchantments: #{e.message}"
  end

  def archetype!(name, definition:, kind: :standard)
    found = Archetype.where(user_id: user.chore_household_user_ids).find_by("lower(name) = ?", name.downcase)
    reuse(found) { Archetype.create!(user: user, name: name, kind: kind, definition: definition) }
  end

  def instance!(name, archetype, definition: {})
    reuse(Familiar::Instances.find(user, name)) {
      Enchantments::Engine.create!(archetype.user, archetype, name, definition: definition)
    }
  end

  # A button whose spell leaves a key for Familiar, so "set the hall button to
  # ..." has something to fill. Any key they already have is used instead.
  def command_slot!
    found = Spell.active.enabled.where(user: user).where("code LIKE ?", "%Familiar.command(%").first
    reuse(found) {
      Spell.create!(
        user: user, name: "Hall Button", attunement: "hall-button", enabled: true,
        description: "The button in the hall, for the eval world",
        code: %(cmd = Familiar.command("Hall Button")::Boolean)
      )
    }
  end

  # `answer_summons` and `skip_summons` both need something unanswered sitting
  # there, and neither probe says anything at all without one.
  def summonses!
    reuse(user.summonses.unanswered.first) {
      # The REAL shape: `options` is an array of question hashes and
      # `answer_type` is null. A bare hash here isn't just unanswerable — it
      # took down 34 turns of a run, because `Array(a_hash)` yields pairs and
      # Familiar::Errors re-raises in development.
      Summons.create!(
        user:     user,
        question: "Evening check-in",
        options:  [
          { "type" => "select", "question" => "How did you sleep?", "choices" => ["Badly", "Fine", "Great"], "default" => "" },
          { "type" => "text", "question" => "Anything worth noting?", "default" => "" },
        ],
      )
    }
  rescue StandardError => e
    warn "[eval world] no summons: #{e.message}"
  end

  # Deliberately NOT here: an open question from the other companion. A relay
  # is answerable on the NEXT thing the person says and passed over after that,
  # so one built at world time is stale by the second probe — and visible to
  # the first, which is worse. `relay_answer`'s probe seeds its own, one turn
  # before it needs it. See `seed:` in lib/tasks/familiar_eval.rake.
  # Reminders and relays both hang off a thread, and a person who has never
  # opened the familiar has none — which quietly skipped every reminder probe rather
  # than failing, and reported them as preconditions nobody could meet.
  # THE EVAL THREAD, not their oldest one.
  #
  # `upcoming_reminders` is scoped to the conversation on purpose (see
  # Familiar::Context) — Familiar notices the reminders in the thread it's speaking
  # in. Seeded into some other thread they're invisible, and four probes in the
  # 21 Aug run were told "I don't see a tomato reminder to move" about a
  # reminder the precondition check had just confirmed was there.
  #
  # Deliberately NOT tracked: a companion thread is furniture rather than test
  # data, the next run reuses it, and tearing one down means deleting messages
  # that FamiliarUsage rows point at.
  def conversation
    @conversation ||= user.conversations.evals.find_by(name: EVAL_THREAD) ||
      user.conversations.create!(
        name: EVAL_THREAD, mode: :familiar, familiar_theme: "byte", metadata: { "eval" => true },
      )
  end
end
