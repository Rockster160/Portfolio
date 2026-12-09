require "rails_helper"

# Their briefing changed by talking to Buddy lands on the same prompt the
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

  it "adds a line after the ones already there" do
    run(add: "Remind them to get some exercise in. {25%}")

    expect(Buddy::BriefingPrefs.prompt(user)).to eq("#{Buddy::BriefingPrefs::DEFAULT_PROMPT}\nRemind them to get some exercise in. {25%}")
  end

  it "swaps one line for another, and takes a part out", :aggregate_failures do
    Buddy::BriefingPrefs.save!(user, prompt: "[weather]\n[chores]\nRemind them to stretch.")
    run(remove: "stretch", add: "Remind them to go for a walk.")
    run(remove: "[weather]")

    expect(Buddy::BriefingPrefs.prompt(user)).to eq("[chores]\nRemind them to go for a walk.")
  end

  it "refuses braces it doesn't understand and asks for something to do", :aggregate_failures do
    expect { run(add: "Stretch. {often}") }.to raise_error(/don't know/)
    expect { run({}) }.to raise_error(/say what/)
  end

  it "lists their lines so a request naming one finds the tool" do
    Buddy::BriefingPrefs.save!(user, prompt: "[weather]\nNudge me to exercise. {25%}")

    expect(Buddy::Tools.roster_line(Buddy::Tools[:edit_briefing], user)).to eq("Theirs: Nudge me to exercise. {25%}, [weather].")
  end
end
