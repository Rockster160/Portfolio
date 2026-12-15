require "rails_helper"

# Every write to a completion reaches the Arcana `chore_completion` attunement.
RSpec.describe ChoreCompletion, type: :model do
  let(:user) { create(:user) }
  let!(:chore) { create(:chore, created_by_user: user, name: "Wordle", reward_pebbles: 5) }

  let(:fired) { [] }

  before {
    allow(::Arcana).to receive(:invoke) { |target, scope, payload, **|
      fired << [target, scope, payload.cast_attrs]
    }
  }

  it "fires ONLY :completed on create, carrying who completed it and what it paid" do
    ChoreCompleter.new(chore, user).call

    expect(fired.map { |_t, _s, attrs| attrs[:action] }).to eq([:completed])
    _target, scope, attrs = fired.first
    expect(scope).to eq(:chore_completion)
    expect(attrs[:chore_name]).to eq("Wordle")
    expect(attrs[:paid_pebbles]).to eq(5)
    expect(attrs[:completed_by_user_id]).to eq(user.id)
    expect(attrs[:completed_by_username]).to eq(user.username)
  end

  it "fires :edited on update with saved_changes included" do
    completion = chore.chore_completions.create!(
      user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
    )
    fired.clear

    new_at = 1.hour.ago
    completion.update!(completed_at: new_at)

    expect(fired.length).to eq(1)
    _target, scope, attrs = fired.first
    expect(scope).to eq(:chore_completion)
    expect(attrs[:action]).to eq(:edited)
    expect(attrs[:changes]).to be_a(Hash)
    expect(attrs[:changes]["completed_at"]).to be_an(Array)
    expect(attrs[:changes]["completed_at"].last).to be_within(1.second).of(new_at)
  end

  it "does NOT fire :edited when nothing changed (touch-only save short-circuit)" do
    completion = chore.chore_completions.create!(
      user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
    )
    fired.clear

    completion.save! # no attribute changes

    expect(fired).to be_empty
  end

  it "fires :uncompleted on destroy" do
    completion = chore.chore_completions.create!(
      user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
    )
    fired.clear

    completion.destroy!

    _target, scope, attrs = fired.first
    expect(scope).to eq(:chore_completion)
    expect(attrs[:action]).to eq(:uncompleted)
  end

  describe "household fan-out" do
    let(:other) { create(:user) }
    let!(:household) { share_chore_household!(user, other) }
    let!(:shared_chore) {
      Chore.create!(
        name: "Take trash cans out", created_by_user_id: user.id,
        chore_household: household, sharing_mode: :household, reward_pebbles: 5
      )
    }

    let(:completion_targets) {
      fired.select { |_target, scope, _attrs| scope == :chore_completion }.map { |target, _s, _a| target.id }
    }
    let(:completion_attrs) {
      _target, _scope, attrs = fired.find { |_target, scope, _attrs| scope == :chore_completion }
      attrs
    }

    it "invokes :completed for every household member when a member completes a household chore" do
      shared_chore.chore_completions.create!(
        user: other, completed_at: Time.current, day_key: ChoreDay.current(other),
      )

      expect(completion_targets).to match_array(household.members.pluck(:id))
      expect(completion_attrs[:completed_by_user_id]).to eq(other.id)
      expect(completion_attrs[:completed_by_username]).to eq(other.username)
    end

    it "still fires only for the completing user on a personal chore" do
      personal = Chore.create!(
        name: "Wordle Solo", created_by_user_id: other.id,
        chore_household: household, sharing_mode: :personal, reward_pebbles: 5
      )
      personal.chore_completions.create!(
        user: other, completed_at: Time.current, day_key: ChoreDay.current(other),
      )

      expect(completion_targets).to eq([other.id])
    end

    # Crediting somebody must not hand them your automations: the credited
    # user and the recorder both hear about it, and the credit stays theirs.
    describe "a personal chore marked done on somebody else's behalf" do
      let!(:personal) {
        Chore.create!(
          name: "Pickup RX", created_by_user_id: user.id,
          chore_household: household, sharing_mode: :personal, reward_pebbles: 5
        )
      }

      it "fires for the credited user and the recorder only, saying who did which", :aggregate_failures do
        third = create(:user, chore_household: household)

        completion = ChoreCompleter.new(personal, other, at: Time.current, recorded_by: user).call.completion

        expect(completion_targets).to contain_exactly(other.id, user.id)
        expect(completion_targets).not_to include(third.id)
        expect(completion_attrs).to include(
          completed_by_user_id: other.id, completed_by_username: other.username,
          recorded_by_user_id: user.id, recorded_by_username: user.username,
          credited_to_other: true
        )
        expect(completion.user_id).to eq(other.id)
        expect(completion.recorded_by_user_id).to eq(user.id)
        expect(completion.paid_pebbles).to be > 0
      end

      it "reads the recorder off an ordinary tap without storing a second copy" do
        completion = ChoreCompleter.new(personal, other, at: Time.current, recorded_by: other).call.completion

        expect(completion.recorded_by_user_id).to be_nil
        expect(completion.recorder).to eq(other)
        expect(completion).not_to be_credited_to_other
        expect(completion_targets).to eq([other.id])
      end
    end
  end
end
