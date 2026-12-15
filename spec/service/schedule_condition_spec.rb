require "rails_helper"

# A condition decides whether a scheduled reminder still goes out ("charge the
# car if the chore isn't done yet"). Most conditions are a SEARCH, in the syntax
# the whole app already searches with.
RSpec.describe ScheduleCondition do
  let(:user)       { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:chore)     { create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car") }

  before { user.update!(chore_household_id: household.id) }

  def completed!(at: Time.current, on: chore, by: user)
    ChoreCompletion.create!(
      chore: on, user: by, completed_at: at, day_key: ChoreDay.current(by, at: at),
    )
  end

  def condition(over = {})
    { find: :chore_completions, query: %q{name:"Charge Villager Car" is:today}, expect: :missing }.merge(over)
  end

  describe "a chore that may already be done" do
    it "fires while the chore is still outstanding" do
      expect(described_class.met?(condition, user: user)).to be(true)
    end

    it "goes quiet once the chore is done" do
      completed!

      expect(described_class.met?(condition, user: user)).to be(false)
    end

    # The other polarity is just as real: "once I've logged a workout, ..."
    it "reads the other way round when told to expect a hit" do
      expect(described_class.met?(condition(expect: :found), user: user)).to be(false)
      completed!
      expect(described_class.met?(condition(expect: :found), user: user)).to be(true)
    end
  end

  # A stored condition runs on days it wasn't written on, so `time>2026-08-12`
  # is useless in one — it's fixed to the day someone typed it.
  describe "relative windows" do
    it "ignores a completion from a previous day" do
      completed!(at: 3.days.ago)

      expect(described_class.met?(condition, user: user)).to be(true)
    end

    it "sees one from earlier in the week when asked for the week" do
      completed!(at: 3.days.ago)
      wide = condition(query: %q{name:"Charge Villager Car" is:week})

      expect(described_class.met?(wide, user: user)).to be(false)
    end

    # Chore days end at the household reset, not at midnight, so a chore ticked
    # off at 1am belongs to the evening it was part of — and the reset is 4am
    # WHERE THEY LIVE. The app sets no `config.time_zone`, so an evaluation that
    # didn't enter the person's zone would cut the day on UTC's 4am and file an
    # 11pm completion under tomorrow.
    it "counts a 1am completion against the day before, in their zone" do
      tz = ActiveSupport::TimeZone["America/Denver"]

      travel_to(tz.parse("2026-08-13 01:00")) do
        completed!
        expect(described_class.met?(condition, user: user)).to be(false)
      end
    end

    it "still files a late-evening completion under the day it belonged to" do
      tz = ActiveSupport::TimeZone["America/Denver"]

      travel_to(tz.parse("2026-08-12 23:30")) do
        completed!
        expect(described_class.met?(condition, user: user)).to be(false)
      end
    end

    # A window word nobody defined must narrow to nothing, never widen to
    # everything: a filter that silently matched all rows would read as
    # "condition satisfied" and fire the thing it was meant to hold back.
    it "matches nothing on a window word it doesn't know" do
      completed!
      nonsense = condition(query: %q{name:"Charge Villager Car" is:fortnight}, expect: :found)

      expect(described_class.met?(nonsense, user: user)).to be(false)
    end
  end

  describe "whose rows it can see" do
    # A shared chore is done when ANYONE does it. Scoped to one person, "is it
    # done yet" would nag whoever didn't happen to be the one who did it.
    it "counts a housemate's completion of a shared chore" do
      partner = create(:user)
      ChoreHouseholdMembership.create!(chore_household: household, user: partner, role: :member)
      partner.update!(chore_household_id: household.id)
      completed!(by: partner)

      expect(described_class.met?(condition, user: user)).to be(false)
    end

    # `Model.query` carries a comment saying it drops the current relation and
    # loses user filtering. Built on that, every condition would answer about
    # the whole database.
    it "cannot see another household's completions" do
      stranger = create(:user)
      away = ChoreHousehold.create!(name: "Elsewhere", owner_user: stranger)
      stranger.update!(chore_household_id: away.id)
      theirs = create(:chore, created_by_user: stranger, chore_household: away, name: "Charge Villager Car")
      completed!(on: theirs, by: stranger)

      expect(described_class.met?(condition, user: user)).to be(true)
    end
  end

  describe "refusing what it can't answer" do
    it "has no condition to check when nothing was given" do
      expect(described_class.met?(nil, user: user)).to be(true)
      expect(described_class.met?({}, user: user)).to be(true)
      expect(described_class.present?(nil)).to be(false)
    end

    it "refuses a set that isn't on the list" do
      expect { described_class.met?(condition(find: :squirrels), user: user) }.to raise_error(/no condition set/)
    end

    it "refuses a set with no query to search it with" do
      expect { described_class.met?(condition(query: " "), user: user) }.to raise_error(/needs a query/)
    end

    it "refuses a polarity that means nothing" do
      expect { described_class.met?(condition(expect: :maybe), user: user) }.to raise_error(/found or missing/)
    end

    it "keeps string keys working, since that's what jsonb hands back" do
      stored = { "find" => "chore_completions", "query" => %q{name:"Charge Villager Car" is:today}, "expect" => "missing" }

      expect(described_class.met?(stored, user: user)).to be(true)
    end
  end

  # The breaker syntax splits on whitespace, so an unquoted multi-word value is
  # a DIFFERENT query — and one that still runs, still returns rows, and looks
  # right. `name:Charge Villager Car` is `name:Charge` AND the loose words
  # "Villager" and "Car", each searched across every indexed column.
  #
  # Left unquoted, every spec in this file passed for the wrong reason: the
  # free-text halves matched the chore name on their own.
  describe "quoting" do
    def parse(q) = ::Tokenizing::Node.parse(q)

    it "reads a quoted value as one term" do
      node = parse(%q{name:"Charge Villager Car" is:today})

      expect(node.conditions.length).to eq(2)
      expect(node.conditions.first.conditions).to eq("Charge Villager Car")
    end

    it "splits an unquoted one into a term plus loose words" do
      node = parse("name:Charge Villager Car is:today")

      expect(node.conditions.first.conditions).to eq("Charge")
      expect(node.conditions).to include("Villager", "Car")
    end

    # The consequence, stated as behavior rather than as parse trees: an
    # unquoted condition answers about a chore it was never pointed at.
    it "matches the wrong chore when the value isn't quoted" do
      other = create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Bike")
      completed!(on: other)

      loose = condition(query: "name:Charge Villager is:today")
      tight = condition(query: %q{name:"Charge Villager Car" is:today})

      expect(described_class.met?(loose, user: user)).to be(false) # thinks the car is done
      expect(described_class.met?(tight, user: user)).to be(true)  # correctly, it isn't
    end
  end

  # Nothing here is about chores. Every set has to be able to answer a bare
  # query without blowing up in SQL — which is exactly how ChoreCompletion's
  # cross-table `name:` term was found to have been broken all along.
  describe "the whole whitelist" do
    it "can run a search against every set it offers" do
      described_class.sets.each do |set|
        condition = { find: set, query: "anything", expect: :found }
        expect { described_class.met?(condition, user: user) }.not_to(
          raise_error,
          "#{set} could not answer a plain query",
        )
      end
    end

    it "scopes every set to this person's own rows" do
      described_class.sets.each do |set|
        scope = described_class::SETS.fetch(set).call(user)
        expect(scope.to_sql).to match(/WHERE/), "#{set} has no ownership filter at all"
      end
    end

    it "answers about action events, the same as anything else" do
      ActionEvent.create!(user: user, name: "workout", timestamp: Time.current)
      done = { find: :action_events, query: %q{name:"workout"}, expect: :found }

      expect(described_class.met?(done, user: user)).to be(true)
      expect(described_class.met?(done.merge(query: %q{name:"nap"}), user: user)).to be(false)
    end
  end

  # Anything they can wire, they can gate a schedule on: a sensor, a device, an
  # API, a calculation. The search sets can only ever cover rows in this app.
  describe "asking one of their own sigils" do
    let(:sigil) { instance_double(Spell, name: "Is The Car Plugged In") }

    def arcana(over = {})
      { kind: :arcana, spell: "Is The Car Plugged In", expect: :truthy }.merge(over)
    end

    def answers(value)
      allow(described_class).to receive(:resolve_spell).and_return(sigil)
      allow(sigil).to receive(:execute).and_return(instance_double(CastLog, result: value))
    end

    # A sigil that returns nothing has REPORTED nothing, and "no answer" must
    # never read as "yes, go ahead" — that's the direction that fires things
    # nobody asked for.
    it "reads a yes or a plain value as truthy, and silence or a no-word as falsy" do
      answers_by_word = {
        "true"    => true,
        "72"      => true,
        ""        => false,
        "false"   => false,
        "0"       => false,
        "no"      => false,
        "off"     => false,
        "none"    => false,
        "unknown" => false,
      }

      answers_by_word.each do |said, truthy|
        answers(said)

        expect(described_class.met?(arcana, user: user)).to be(truthy), said.inspect
        expect(described_class.met?(arcana(expect: :falsy), user: user)).to be(!truthy), said.inspect
      end
    end

    it "refuses a polarity that belongs to the other kind" do
      expect { described_class.met?(arcana(expect: :missing), user: user) }.to raise_error(/truthy or falsy/)
    end

    # Names re-resolve on every run, the way ritual steps and reminder commands
    # do, so a renamed sigil degrades to an unanswerable condition rather than
    # quietly running the nearest thing to it.
    it "raises rather than running the nearest match when the name stops resolving" do
      expect { described_class.met?(arcana, user: user) }.to raise_error(/no sigil matches/)
    end
  end

  # FeatureRequest 6, 4 Sep: "If I'm not home by 12:50, set Whisper Quiet for an
  # hour." The familiar set the 12:50 part, said it had no home-away check wired, and
  # was told "that's not what's needed at all" - an unconditional version of a
  # conditional instruction is a different instruction.
  describe "where the person is" do
    let(:home_coord) { [40.48049, -111.99816] }

    def place!(name, coord)
      contact = Contact.create!(user: user, name: name)
      Address.create!(
        user: user, contact: contact, street: "#{name} St",
        lat: coord[0], lng: coord[1], primary: true,
      )
      contact
    end

    def at(coord)
      allow(::LocationCache).to receive(:last_coord).and_return(coord)
    end

    def where(over = {})
      { kind: :location, place: "home", expect: :at }.merge(over)
    end

    before do
      allow(user).to receive(:me?).and_return(true)
      place!("Home", home_coord)
    end

    # Same radius LocationCache and TravelResolver already treat as the house,
    # so "am I home" answers one way across the whole app.
    it "answers at and away by the house radius, driveway in and the next suburb out" do
      {
        home_coord                              => true,
        [home_coord[0] + 0.0005, home_coord[1]] => true,
        [home_coord[0] + 0.02, home_coord[1]]   => false,
        [40.7608, -111.8910]                    => false,
      }.each do |coord, home|
        at(coord)

        expect(described_class.met?(where, user: user)).to be(home), coord.inspect
        expect(described_class.met?(where(expect: :away), user: user)).to be(!home), coord.inspect
      end
    end

    it "takes a place by name" do
      place!("The Gym", [40.5, -111.9])
      at([40.5, -111.9])

      expect(described_class.met?(where(place: "The Gym"), user: user)).to be(true)
      expect(described_class.met?(where, user: user)).to be(false)
    end

    # The same cascade `remind_when` resolves a travel lookout through, so a
    # condition and a lookout agree about where somewhere is.
    it "takes the way a person says a place" do
      place!("Chelsea", [40.5, -111.9])
      at([40.5, -111.9])

      expect(described_class.met?(where(place: "Chelsea's place"), user: user)).to be(true)
    end

    it "defaults to home when no place is named" do
      at(home_coord)

      expect(described_class.met?({ kind: :location }, user: user)).to be(true)
    end

    # Three ways of NOT KNOWING, and none of them may read as "no". "If I am
    # not home, do X" would otherwise fire hardest exactly when the app has no
    # idea where they are. The caller decides what an unanswerable condition
    # means - see ReminderFirer, which fires anyway and says so.
    it "raises rather than answering when nothing has reported a position" do
      at(nil)

      expect { described_class.met?(where, user: user) }.to raise_error(/no position/)
    end

    it "raises rather than answering when the place is nowhere it knows" do
      at(home_coord)

      expect { described_class.met?(where(place: "Narnia"), user: user) }.to raise_error(/Narnia/)
    end

    it "raises for anybody but the owner, whose position is the only one kept" do
      at(home_coord)
      allow(user).to receive(:me?).and_return(false)

      expect { described_class.met?(where, user: user) }.to raise_error(/owner/)
    end

    it "refuses a polarity that belongs to another kind" do
      expect { described_class.met?(where(expect: :truthy), user: user) }.to raise_error(/at or away/)
    end

    # Every other kind is recognised by its payload; this one has no required
    # payload at all, so it has to be recognised by its `kind`.
    it "is still a condition with nothing but a kind on it" do
      expect(described_class.present?({ kind: :location })).to be(true)
    end

    it "leaves an empty condition as no condition" do
      expect(described_class.present?({})).to be(false)
      expect(described_class.met?({}, user: user)).to be(true)
    end
  end

  describe "which press started the run" do
    let(:hold) { { press: "hold" } }

    it "holds for that press and not another", :aggregate_failures do
      expect(described_class.met?(hold, user: user, press: "hold")).to be(true)
      expect(described_class.met?(hold, user: user, press: "single")).to be(false)
      expect(described_class.met?(hold.merge(expect: :is_not), user: user, press: "single")).to be(true)
    end

    it "can't be answered when nothing was pressed" do
      expect { described_class.met?(hold, user: user) }.to raise_error(/no button press/)
    end

    it "is answered inside a group", :aggregate_failures do
      either = { kind: :any, of: [hold, { press: "double" }] }

      expect(described_class.met?(either, user: user, press: "double")).to be(true)
      expect(described_class.met?(either, user: user, press: "single")).to be(false)
    end

    it "is only taken from a caller that runs from a button", :aggregate_failures do
      expect { described_class.validate!(hold, user) }.to raise_error(/something a button runs/)
      expect(described_class.validate!(hold, user, presses: true)).to include(kind: :press, press: "hold")
      expect { described_class.normalize({ press: "squeeze" }) }.to raise_error(/single, double or hold/)
    end

    it "says which press it waits for" do
      expect(described_class.describe(hold)).to eq("only if it's a hold press")
    end
  end

  # Device state, a window of the day, and several conditions at once: "if the
  # garage is open, it's after ten and I'm not home".
  describe "rules" do

    def device(name, state)
      allow(Familiar::DeviceStates).to receive(:find).and_call_original
      allow(Familiar::DeviceStates).to receive(:find).with(user, name).and_return({ device: name, state: state })
    end

    describe "a device" do
      it "goes ahead when the device reports that state" do
        device("Garage Door", "open")

        expect(described_class.met?({ device: "Garage Door", state: "open" }, user: user)).to be(true)
      end

      it "holds back when it reports another" do
        device("Garage Door", "close")

        expect(described_class.met?({ device: "Garage Door", state: "open" }, user: user)).to be(false)
      end

      # Sensors report the bare verb; people say the adjective.
      it "reads closed as close" do
        device("Garage Door", "close")

        expect(described_class.met?({ device: "Garage Door", state: "closed" }, user: user)).to be(true)
      end

      it "takes the other polarity" do
        device("Porch Light", "on")

        expect(described_class.met?({ device: "Porch Light", state: "on", expect: :is_not }, user: user)).to be(false)
      end

      it "can't be answered for a device that never reports" do
        allow(Familiar::DeviceStates).to receive(:find).and_return(nil)

        expect { described_class.met?({ device: "Moat", state: "full" }, user: user) }.to raise_error(/no device/)
      end

      it "refuses one with no state to compare" do
        expect { described_class.normalize({ device: "Garage Door" }) }.to raise_error(/needs the state/)
      end
    end

    describe "a time of day" do
      def at(clock, &block)
        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 #{clock}"), &block) # a Friday
      end

      it "is inside a plain window" do
        at("15:00") { expect(described_class.met?({ after: "14:00", before: "16:00" }, user: user)).to be(true) }
        at("16:30") { expect(described_class.met?({ after: "14:00", before: "16:00" }, user: user)).to be(false) }
      end

      it "runs a window that ends before it starts over midnight" do
        night = { after: "10pm", before: "6am" }
        at("23:30") { expect(described_class.met?(night, user: user)).to be(true) }
        at("05:00") { expect(described_class.met?(night, user: user)).to be(true) }
        at("12:00") { expect(described_class.met?(night, user: user)).to be(false) }
      end

      it "reads the day in their zone" do
        at("21:00") {
          expect(described_class.met?({ days: "weekdays" }, user: user)).to be(true)
          expect(described_class.met?({ days: "sat,sun" }, user: user)).to be(false)
        }
      end

      it "refuses a time it can't read" do
        expect { described_class.normalize({ after: "teatime" }) }.to raise_error(/time of day/)
      end
    end

    describe "several at once" do
      let(:rule) {
        described_class.from_rows(
          JSON.generate([{ device: "Garage Door", state: "open" }, { after: "22:00", before: "06:00" }]),
        )
      }

      it "needs every one" do
        device("Garage Door", "open")

        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 23:00")) {
          expect(described_class.met?(rule, user: user)).to be(true)
        }
        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 15:00")) {
          expect(described_class.met?(rule, user: user)).to be(false)
        }
      end

      it "takes any one when asked to" do
        device("Garage Door", "close")
        either = described_class.from_rows(
          [{ device: "Garage Door", state: "open" }, { after: "22:00", before: "06:00" }],
          match: :any,
        )

        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 23:00")) {
          expect(described_class.met?(either, user: user)).to be(true)
        }
      end

      # The answerable part settles it; only a deciding unknown raises.
      it "says no at 3pm whatever the sensor is doing" do
        allow(Familiar::DeviceStates).to receive(:find).and_return(nil)

        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 15:00")) {
          expect(described_class.met?(rule, user: user)).to be(false)
        }
        travel_to(Time.find_zone("America/Denver").parse("2026-10-23 23:00")) {
          expect { described_class.met?(rule, user: user) }.to raise_error(/no device/)
        }
      end

      it "stores a group of one as that one" do
        expect(described_class.from_rows([{ after: "22:00" }])).to eq(kind: :time, after: "22:00", expect: :inside)
      end

      it "is no condition at all when the list is empty" do
        expect(described_class.from_rows("[]")).to be_nil
      end

      it "folds in a single check given the older way" do
        combined = described_class.from_rows([{ after: "22:00" }], also: { kind: :location, place: "home", expect: :away })

        expect(combined[:kind]).to eq(:all)
        expect(combined[:of].pluck(:kind)).to contain_exactly(:location, :time)
      end

      it "round-trips through a jsonb column" do
        stored = JSON.parse(rule.to_json)

        expect(described_class.normalize(stored)).to eq(described_class.normalize(rule))
      end

      it "checks a device exists when it's set" do
        allow(Familiar::DeviceStates).to receive(:find).and_return(nil)

        expect { described_class.validate!(rule, user) }.to raise_error(/no device called "Garage Door"/)
      end
    end
  end
end
