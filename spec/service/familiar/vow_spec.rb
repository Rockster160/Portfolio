require "rails_helper"

# A PURE vow: a raw scope put on the clock, optionally behind a check.
#
# "If I've done the villager car by 8, fire villager:car:charged" needs no spell
# to be named and no access to be granted — an invocation is an announcement, not a
# call. `invoke_spell` can only reach what's in the person's `attuned_spells`
# index, which is the right gate for "run this automation now" and the wrong one
# for "publish this event". Whatever is attuned runs as its own owner, exactly
# as it would if the invocation came from anywhere else.
RSpec.describe "vow" do
  let(:user)       { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let!(:chore) {
    create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
  }
  let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }
  let(:talent) { Familiar::Talents[:vow] }
  let(:at)     { 3.hours.from_now.iso8601 }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(::Arcana).to receive(:invoke).and_return(true)
    allow(::Arcana::Vows).to receive(:add_job)
    user.update!(chore_household_id: household.id)
  end

  def confirm(payload) = talent[:confirm].call({ at: at }.merge(payload), ctx)

  def create!(payload)
    args = { at: at }.merge(payload)
    talent[:execute].call(args.merge(confirm(payload)[:resolved]), ctx)
  end

  def scheduled = Vow.where(user_id: user.id)

  describe "the vow itself" do
    it "schedules a raw scope with no spell named, at the time given, with no condition", :aggregate_failures do
      create!(scope: "villager")

      expect(scheduled.count).to eq(1)
      expect(scheduled.first.invoke).to eq("villager")
      expect(scheduled.first.execute_at).to be_within(2.seconds).of(Time.zone.parse(at))
      expect(scheduled.first.condition).to be_nil
    end

    # The gate `invoke_spell` applies is the whole point of NOT applying it
    # here. Nothing in this path consults the index.
    it "schedules a scope that matches no spell the person can reach" do
      expect { create!(scope: "nothing:listens:to:this") }.to change { scheduled.count }.by(1)
    end

    # An attunement reads `scope:rest` as a scope plus a filter, and that's how a
    # person says one out loud too.
    it "splits a colon-separated scope the way an attunement reads it, merging explicit data over it" do
      create!(scope: "villager:car:charged", data: "who:rocco")
      row = scheduled.first

      expect(row.invoke).to eq("villager")
      expect(row.data).to include("car" => "charged", "who" => "rocco")
    end

    # Creating the row is only half of scheduling one - something has to put a
    # runner on the clock. Arcana::Vows owns both halves and the split between
    # them: anything inside REDIS_OFFSET gets a Sidekiq job now...
    it "puts a runner on the clock for something firing soon" do
      create!(scope: "villager", at: 3.minutes.from_now.iso8601)

      expect(::Arcana::Vows).to have_received(:add_job)
    end

    # ...and anything further out is deliberately left for ProphecyWorker's
    # every-minute sweep, which is what stops a vow set for next month from
    # sitting in Redis for a month. Built by hand with Vow.create!
    # it would be in neither place.
    it "leaves one further out for the every-minute sweep to pick up" do
      create!(scope: "villager")

      expect(::Arcana::Vows).not_to have_received(:add_job)
      expect(Vow.not_scheduled.where(user_id: user.id)).to include(scheduled.first)
    end

    it "refuses a time that has already gone, or an empty scope", :aggregate_failures do
      expect { confirm(scope: "villager", at: 2.hours.ago.iso8601) }.to raise_error(/already passed/)
      expect { confirm(scope: " ") }.to raise_error(/needs a scope/)
    end
  end

  describe "with a check on it" do
    let(:checked) {
      {
        scope:        "villager:car:charged",
        check:        :chore_completions,
        check_query:  %q{name:"Charge Villager Car" is:today},
        check_expect: :found,
      }
    }

    def completed!
      ChoreCompletion.create!(
        chore: chore, user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
      )
    end

    def run! = VowRunnerWorker.new.execute_continually(user)

    it "stores the check on the scheduled row" do
      create!(checked)

      expect(scheduled.first.condition).to include(
        "kind" => "search", "find" => "chore_completions", "expect" => "found",
      )
    end

    # The whole sentence, end to end: at 8 it looks, and it fires only if the
    # chore actually got done.
    it "fires when the chore was done" do
      create!(checked)
      completed!
      scheduled.first.update!(execute_at: 1.minute.ago)

      run!

      expect(::Arcana).to have_received(:invoke).with(user, "villager", any_args)
    end

    # A skip is invisible by design, so it leaves a failed receipt.
    it "stays quiet when it wasn't, leaving a receipt for the skip", :aggregate_failures do
      create!(checked)
      scheduled.first.update!(execute_at: 1.minute.ago)

      run!

      expect(::Arcana).not_to have_received(:invoke).with(user, "villager", any_args)
      chip = convo.messages.where(direction: :inbound).last
      expect(chip.metadata["kind"]).to eq("familiar_activity")
      expect(chip.metadata["ok"]).to be(false)
    end

    it "refuses a check that is more than one kind of check" do
      expect { confirm(checked.merge(check_spell: "Something")) }.to raise_error(/not more than one/)
      expect { confirm(checked.merge(check_place: "home")) }.to raise_error(/not more than one/)
    end
  end

  # "If I'm not home by 12:50, set Whisper Quiet" - the place is a condition
  # checked at fire time.
  describe "gating on where they are" do
    let(:home) { [40.48049, -111.99816] }

    before do
      allow(user).to receive(:me?).and_return(true)
      contact = user.contacts.create!(name: "Home")
      contact.addresses.create!(user: user, street: "1 Home St", lat: home[0], lng: home[1], primary: true)
      allow(::LocationCache).to receive(:last_coord).and_return(home)
    end

    def run! = VowRunnerWorker.new.execute_continually(user)

    def quiet(over = {})
      { scope: "whisper:quiet", check_place: "home", check_expect: :away }.merge(over)
    end

    it "stores the place and the side of it that has to be true" do
      create!(quiet)

      expect(scheduled.first.condition).to include(
        "kind" => "location", "place" => "home", "expect" => "away",
      )
    end

    it "holds the vow back while they are home" do
      create!(quiet)
      Vow.where(user_id: user.id).update_all(execute_at: 1.minute.ago)

      run!

      expect(::Arcana).not_to have_received(:invoke).with(user, "whisper", hash_including("data" => "quiet"), any_args)
    end

    it "fires it once they are not" do
      create!(quiet)
      allow(::LocationCache).to receive(:last_coord).and_return([40.7608, -111.8910])
      Vow.where(user_id: user.id).update_all(execute_at: 1.minute.ago)

      run!

      # `whisper:quiet` is split into a scope and its filter by confirm, which
      # is how an attunement reads one and how a person says one.
      expect(::Arcana).to have_received(:invoke).with(user, "whisper", hash_including("data" => "quiet"), any_args)
    end

    # The half that can be wrong forever, caught while the person is still in
    # the conversation.
    it "refuses a place it has never heard of" do
      expect { confirm(quiet(check_place: "Narnia")) }.to raise_error(/Narnia/)
    end

    # The mirror of the `arcana` rule: running THIS one needs a position the phone
    # may not have reported yet, and not knowing where somebody is right now is
    # no argument against scheduling something for 12:50.
    it "does not need a current position to be scheduled at all" do
      allow(::LocationCache).to receive(:last_coord).and_return(nil)

      expect { confirm(quiet) }.not_to raise_error
    end
  end
end
