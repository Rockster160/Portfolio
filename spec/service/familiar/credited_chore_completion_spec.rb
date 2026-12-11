require "rails_helper"

# Marking a chore done on behalf of somebody else in the house. The credit has
# to land on THEM - pebbles, streak, their card - while the row still records
# who actually pressed it, because that is what keeps the recorder's own
# automations firing (see ChoreCompletion#invocation_targets).
RSpec.describe "Familiar credited chore completion" do
  # The chore day turns over at 4am local, so a run before then reads
  # "yesterday" as two days back.
  around { |example| travel_to(Time.utc(2026, 9, 16, 18, 0)) { example.run } }

  let(:recorder) { create(:user, username: "rowan") }
  let(:housemate) { create(:user, username: "wren") }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: recorder) }
  let!(:chore) { household.chores.create!(created_by_user: recorder, name: "Recycling", reward_pebbles: 2) }

  before do
    recorder.update!(chore_household_id: household.id)
    housemate.update!(chore_household_id: household.id)
    ChoreHouseholdMembership.create!(chore_household: household, user: housemate, role: :member)
    allow(::Arcana).to receive(:invoke)
    allow(ChoreBroadcaster).to receive(:broadcast_changes!)
  end

  def run(payload, user: recorder)
    talent   = Familiar::Talents[:complete_chore]
    confirm  = talent[:confirm].call(payload, Familiar::TalentContext.new(user))
    resolved = payload.merge(confirm[:resolved])
    # Familiar::Oracle::Turn asks this between resolving and running, and it is the
    # only thing standing between a clarification and a duplicate row.
    talent[:guard]&.call(resolved, Familiar::TalentContext.new(user))
    result   = talent[:execute].call(resolved, Familiar::TalentContext.new(user))
    [result, resolved, confirm, talent]
  end

  it "credits and pays the housemate, records who marked it, and tells both people's devices", :aggregate_failures do
    result, resolved, _confirm, talent = nil
    expect { result, resolved, _confirm, talent = run({ chore: "Recycling", credit_to: "wren" }) }
      .to change { housemate.reload.chore_completions.sum(:paid_pebbles) }.by(2)
    completion = ChoreCompletion.find(result[:chore_completion_id])

    expect(resolved[:credit_user_id]).to eq(housemate.id)
    expect(completion.user).to eq(housemate)
    expect(completion.recorded_by_user).to eq(recorder)
    expect(completion.anonymous).to be(false)
    expect(recorder.reload.chore_completions.count).to eq(0)
    expect(talent[:label].call(resolved, Familiar::TalentContext.new(recorder))[:sub]).to include("wren")

    expect(ChoreBroadcaster).to have_received(:broadcast_changes!).with(housemate, anything, anything)
    expect(ChoreBroadcaster).to have_received(:broadcast_changes!).with(recorder, anything, anything)

    # The recorder can still reach it to edit or undo.
    expect(Familiar::TalentContext.new(recorder).resolve_chore_completion("Recycling")&.id).to eq(completion.id)
  end

  it "leaves an ordinary completion untouched" do
    result, resolved = run({ chore: "Recycling" })
    completion = ChoreCompletion.find(result[:chore_completion_id])

    expect(resolved).not_to have_key(:credit_user_id)
    expect(completion.user).to eq(recorder)
    expect(completion.recorded_by_user).to be_nil
  end

  it "treats crediting yourself as an ordinary completion" do
    result, resolved = run({ chore: "Recycling", credit_to: "rowan" })
    completion = ChoreCompletion.find(result[:chore_completion_id])

    expect(resolved).not_to have_key(:credit_user_id)
    expect(completion.recorded_by_user).to be_nil
  end

  it "refuses a name nobody in the house goes by" do
    expect { run({ chore: "Recycling", credit_to: "Marguerite" }) }
      .to raise_error(/nobody in the house/)
  end

  it "records against the credited person's own half of a split chore" do
    mine = household.chores.create!(
      created_by_user: recorder, name: "Teeth (mine)", parent_chore: chore, assigned_to_user: recorder,
    )
    theirs = household.chores.create!(
      created_by_user: recorder, name: "Teeth (theirs)", parent_chore: chore, assigned_to_user: housemate,
    )
    result, = run({ chore: "Recycling", credit_to: "wren" })

    expect(ChoreCompletion.find(result[:chore_completion_id]).chore).to eq(theirs)
    expect(mine.chore_completions.count).to eq(0)
  end

  describe "undoing one" do
    before { allow(ChoreStreak).to receive(:rebuild_for!) }

    it "rebuilds the credited person's streak, not the actor's" do
      result, = run({ chore: "Recycling", credit_to: "wren" })
      completion = ChoreCompletion.find(result[:chore_completion_id])

      ChoreCompletionUndoer.call(recorder, completion)

      expect(ChoreStreak).to have_received(:rebuild_for!).with(housemate, chore)
      expect(ChoreStreak).not_to have_received(:rebuild_for!).with(recorder, chore)
    end
  end

  # `merge_key` settles duplicates within one card and cannot see the card
  # above it, so the guard checks what is already recorded.
  describe "recording the same one twice" do
    it "refuses a second completion for the same person on the same day" do
      run({ chore: "Recycling", credit_to: "wren" })

      expect { run({ chore: "Recycling", credit_to: "wren" }) }
        .to raise_error(/already marked done .* \(#{recorder.first_name} marked it for them\)/)
      expect(chore.chore_completions.count).to eq(1)
    end

    # Two people doing the same chore is two rows, and always was - the
    # duplicate is per PERSON.
    it "lets a housemate do the one the recorder already did" do
      run({ chore: "Recycling" })

      expect { run({ chore: "Recycling", credit_to: "wren" }) }.not_to raise_error
      expect(chore.chore_completions.count).to eq(2)
    end

    # The day the row would LAND on, not today. Yesterday is worked out in the
    # person's zone because `ChoreDay` is (4am America/Denver boundary).
    it "reads the backdated day rather than the clock" do
      yesterday = recorder.timezone { (Time.current - 1.day).change(hour: 14) }.iso8601

      run({ chore: "Recycling", at: yesterday, credit_to: "wren" })

      expect { run({ chore: "Recycling", at: yesterday, credit_to: "wren" }) }
        .to raise_error(/already marked done/)
      expect { run({ chore: "Recycling", credit_to: "wren" }) }.not_to raise_error
    end

    # A chore meant to be done several times a day says so, and for those a
    # second row IS the point.
    it "leaves a chore with a daily target alone" do
      water = household.chores.create!(created_by_user: recorder, name: "Water", target_count: 4)
      run({ chore: "Water" })

      expect { run({ chore: "Water" }) }.not_to raise_error
      expect(water.chore_completions.count).to eq(2)
    end
  end
end
