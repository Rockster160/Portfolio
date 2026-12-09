require "rails_helper"

# Their briefing changed by talking to Buddy lands on the same settings the
# Briefing page edits.
RSpec.describe "Buddy edit_briefing tool" do
  let(:user) { create(:user) }
  let(:chat) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }

  def run(payload)
    tool = Buddy::Tools[:edit_briefing]
    normalized, errors = Buddy::Tools.validate_payload(tool, payload)
    raise errors.join(", ") if errors.any?

    ctx = Buddy::ToolContext.new(user, conversation: chat)
    resolved = normalized.merge(tool[:confirm].call(normalized, ctx)[:resolved])
    resolved = JSON.parse(resolved.to_json).symbolize_keys
    tool[:execute].call(resolved, ctx).tap { user.reload }
  end

  it "adds a paragraph after the ones already there" do
    Buddy::BriefingPrefs.save!(user, prompt: "Count down to Friday.")
    run(add: "Remind them to get some exercise in.")

    expect(Buddy::BriefingPrefs.prompt(user)).to eq("Count down to Friday.\n\nRemind them to get some exercise in.")
  end

  it "swaps one paragraph for another in one call" do
    Buddy::BriefingPrefs.save!(user, prompt: "Count down to Friday.\n\nRemind them to stretch.")
    run(remove: "stretch", add: "Remind them to go for a walk.")

    expect(Buddy::BriefingPrefs.prompt(user)).to eq("Count down to Friday.\n\nRemind them to go for a walk.")
  end

  it "switches parts off and back on by name, leaving the prompt alone", :aggregate_failures do
    Buddy::BriefingPrefs.save!(user, prompt: "Keep me.")
    result = run(leave_out: "weather, Chores")

    expect(Buddy::BriefingPrefs.off(user)).to contain_exactly(:weather, :jobs)
    expect(Buddy::BriefingPrefs.prompt(user)).to eq("Keep me.")
    expect(Buddy::Tools[:edit_briefing][:receipt].call(result, nil)).to include("Weather", "Chores")

    run(include: "weather")
    expect(Buddy::BriefingPrefs.off(user)).to eq([:jobs])
  end

  it "says so when there is nothing to change or no such part", :aggregate_failures do
    expect { run({}) }.to raise_error(/say what/)
    expect { run(leave_out: "horoscope") }.to raise_error(/no horoscope part/)
  end

  it "lists their paragraphs so a request naming one finds the tool" do
    Buddy::BriefingPrefs.save!(user, prompt: "Count down to Friday.\n\nNudge me to exercise.")

    expect(Buddy::Tools.roster_line(Buddy::Tools[:edit_briefing], user)).to eq("Theirs: Count down to Friday., Nudge me to exercise..")
  end
end
