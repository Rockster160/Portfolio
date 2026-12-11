require "rails_helper"

# Their briefing changed by talking to Familiar lands on the same prompt the
# Briefing page edits.
RSpec.describe "Familiar edit_briefing talent" do
  let(:user) { create(:user) }
  let(:chat) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  def run(payload)
    talent = Familiar::Talents[:edit_briefing]
    normalized, errors = Familiar::Talents.validate_payload(talent, payload)
    raise errors.join(", ") if errors.any?

    ctx = Familiar::TalentContext.new(user, conversation: chat)
    resolved = normalized.merge(talent[:confirm].call(normalized, ctx)[:resolved])
    resolved = JSON.parse(resolved.to_json).symbolize_keys
    talent[:execute].call(resolved, ctx).tap { user.reload }
  end

  it "adds a line after the ones already there" do
    run(add: "Remind them to get some exercise in. {25%}")

    expect(Familiar::BriefingPrefs.prompt(user)).to eq("#{Familiar::BriefingPrefs::DEFAULT_PROMPT}\nRemind them to get some exercise in. {25%}")
  end

  it "swaps one line for another, and takes a part out", :aggregate_failures do
    Familiar::BriefingPrefs.save!(user, prompt: "[weather]\n[chores]\nRemind them to stretch.")
    run(remove: "stretch", add: "Remind them to go for a walk.")
    run(remove: "[weather]")

    expect(Familiar::BriefingPrefs.prompt(user)).to eq("[chores]\nRemind them to go for a walk.")
  end

  it "refuses braces it doesn't understand and asks for something to do", :aggregate_failures do
    expect { run(add: "Stretch. {often}") }.to raise_error(/don't know/)
    expect { run({}) }.to raise_error(/say what/)
  end

  it "lists their lines so a request naming one finds the talent" do
    Familiar::BriefingPrefs.save!(user, prompt: "[weather]\nNudge me to exercise. {25%}")

    expect(Familiar::Talents.roster_line(Familiar::Talents[:edit_briefing], user)).to eq("Theirs: Nudge me to exercise. {25%}, [weather].")
  end
end
