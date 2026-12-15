require "rails_helper"

# The Arcana half of the same idea: a Vow is made once and fires
# later, so anything it depends on was true when it was SET rather than when it
# runs. A pre-event nudge for a chore that got done in the meantime is the same
# failure as a reminder that reads its "if" out loud.
RSpec.describe VowRunnerWorker, "conditions" do
  let(:user)       { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:chore) {
    create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(::Arcana::Vows).to receive(:broadcast)
    allow(::Arcana).to receive(:invoke).and_return(true)
    user.update!(chore_household_id: household.id)
  end

  def condition(over = {})
    { "find" => "chore_completions", "query" => "name:\"Charge Villager Car\" is:today", "expect" => "missing" }.merge(over)
  end

  def vow!(**attrs)
    Vow.create!(
      user: user, invoke: "custom", execute_at: 1.minute.ago, data: {}, **attrs
    )
  end

  def completed!
    ChoreCompletion.create!(
      chore: chore, user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
    )
  end

  def run!
    VowRunnerWorker.new.execute_continually(user)
  end

  # Every assertion here is scoped to this vow's own name rather than to any
  # call at all: completing a chore fires `chore_completion` through the same
  # method, so a bare `have_received(:invoke)` counts the setup as the thing
  # under test and passes for the wrong reason.
  it "fires while the condition holds" do
    vow!(condition: condition)

    run!

    expect(::Arcana).to have_received(:invoke).with(user, "custom", hash_including(:timestamp), any_args)
  end

  # A skipped vow is a FINISHED vow; left un-completed it would be
  # picked up again on every sweep.
  it "does not fire once the condition stops holding, and completes the row anyway" do
    completed!
    vow = vow!(condition: condition)

    run!

    expect(::Arcana).not_to have_received(:invoke).with(user, "custom", any_args)
    expect(vow.reload.started_at).to be_present
    expect(vow.completed_at).to be_present
  end

  it "leaves a vow with no condition alone" do
    completed!
    vow!

    run!

    expect(::Arcana).to have_received(:invoke).with(user, "custom", any_args).once
  end

  # Same call as the reminder path and for the same reason: a vow that
  # silently didn't run is indistinguishable from one that never existed, and
  # something downstream is usually waiting on it.
  it "fires anyway when the condition can't be evaluated" do
    vow!(condition: condition("find" => "nonsense"))

    run!

    expect(::Arcana).to have_received(:invoke).with(user, "custom", any_args).once
  end
end
