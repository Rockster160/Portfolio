require "rails_helper"

# Making a chore, and changing one, run the moment the familiar proposes them — a
# pre-checked row that unticks back off rather than an empty box waiting on a
# tap. The row is only honest if the dispel works.
RSpec.describe "Familiar chore writes" do
  let(:user)       { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:convo)     {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(::Arcana).to receive(:invoke).and_return(true)
    user.update!(chore_household_id: household.id)
  }

  def propose!(marker)
    msg = convo.messages.create!(
      user: user, direction: :inbound, state: :delivered, body: "ok", delivered_at: Time.current,
    )
    Familiar::ProposalBuilder.create(user: user, message: msg, markers: [marker])
  end

  def untick!(result)
    action = result[:action]
    Familiar::ProposalExecutor.dispel!(action.id, action.buttons.first["id"])
  end

  # Nothing has hung off it yet, so unticking takes it away entirely; one done
  # since stays (Dispel::Dependents).
  it "makes one without a tap, leaves a dispellable ticked row, and deletes it on untick" do
    result = nil
    expect { result = propose!({ talent_name: :create_chore, payload: { name: "Dust shelves" } }) }
      .to change { household.chores.where(name: "Dust shelves").count }.by(1)

    row = result[:action].buttons.first
    expect(row["status"]).to eq("executed")
    expect(row["dispellable"]).to be(true)

    untick!(result)

    expect(Chore.unscoped.where(name: "Dust shelves")).to be_empty
  end

  describe "changing one" do
    let!(:chore) { create(:chore, name: "Vacuum", created_by_user: user) }

    it "lands the change on arrival and puts the old values back when unticked" do
      result = propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", name: "Hoover" } })
      expect(chore.reload.name).to eq("Hoover")

      untick!(result)

      expect(chore.reload.name).to eq("Vacuum")
    end

    # Archiving through the edit talent is still an edit, so unticking has to
    # un-archive rather than leaving it hidden.
    it "brings one back that the edit archived" do
      result = propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", disabled: "true" } })
      expect(chore.reload).to be_archived

      untick!(result)

      expect(chore.reload).not_to be_archived
    end
  end

  # Moving when a chore is next due, without touching how often it repeats.
  #
  # The date is the whole difficulty. A bare "2026-08-05" parsed in Time.zone
  # (UTC app-wide) is 6pm on the 4th locally, and the chore day runs 4am to 4am
  # — so both the zone and the rollover push a naive parse into the day before.
  # Every example fixes the clock where those disagree.
  describe "setting when one is next due" do
    let(:zone)   { ActiveSupport::TimeZone["America/Denver"] }
    let(:now)    { zone.local(2026, 8, 2, 9, 0) }
    let!(:chore) { create(:chore, name: "Vacuum", created_by_user: user) }

    def due_day_after(payload)
      Timecop.freeze(now) { propose!({ talent_name: :edit_chore, payload: payload }) }
      ChoreDay.current(user, at: chore.reload.marked_due_at)
    end

    it "lands on the day they named, not the evening before it, and leaves the recurrence alone" do
      before_rec = chore.recurrence

      expect(due_day_after({ chore: "Vacuum", due: "2026-08-05" })).to eq(Date.new(2026, 8, 5))
      expect(chore.reload.recurrence).to eq(before_rec)
    end

    it "keeps the hour when one is actually given" do
      Timecop.freeze(now) {
        propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "2026-08-05T18:30:00-06:00" } })
      }

      expect(chore.reload.marked_due_at.in_time_zone(zone).hour).to eq(18)
    end

    it "clears one on request" do
      chore.update!(marked_due_at: now)

      Timecop.freeze(now) { propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "none" } }) }

      expect(chore.reload.marked_due_at).to be_nil
    end

    it "puts the old due date back when unticked" do
      chore.update!(marked_due_at: zone.local(2026, 8, 10, 4, 0))
      result = Timecop.freeze(now) {
        propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "2026-08-05" } })
      }

      untick!(result)

      expect(ChoreDay.current(user, at: chore.reload.marked_due_at)).to eq(Date.new(2026, 8, 10))
    end

    # Silently not moving it is the bad outcome: they'd be told it was done.
    it "refuses a date it can't read rather than quietly doing nothing" do
      ctx = Familiar::TalentContext.new(user)

      expect { Familiar::Talents[:edit_chore][:confirm].call({ chore: "Vacuum", due: "sometime-ish" }, ctx) }
        .to raise_error(/couldn't read/i)
    end
  end

  describe "a due date given at creation" do
    it "lands on the day they named" do
      zone = ActiveSupport::TimeZone["America/Denver"]

      Timecop.freeze(zone.local(2026, 8, 2, 9, 0)) {
        propose!({ talent_name: :create_chore, payload: { name: "Water plants", due: "2026-08-05" } })
      }

      chore = household.chores.find_by(name: "Water plants")
      expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(Date.new(2026, 8, 5))
    end
  end
end
