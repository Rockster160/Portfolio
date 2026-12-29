require "rails_helper"

# Every sentence an entry was written from has to stay caught, and every honest
# sentence below has to stay alone - the second list is what keeps a loose
# pattern from sending a turn that was right back for another round.
RSpec.describe Familiar::Claims do
  def ran_for(claim)
    claim.target.is_a?(String) ? Set[claim.target.downcase] : Set[claim.target]
  end

  described_class::CLAIMS.each do |claim|
    describe "#{claim.target} claims" do
      claim.examples.each do |sentence, seen|
        it "catches #{sentence.inspect} (#{seen}) when it didn't run" do
          hits = described_class.unbacked(sentence, ran: Set.new)

          expect(hits.map { |hit| hit.claim.target }).to include(claim.target)
        end

        it "leaves #{sentence.inspect} alone when it did run" do
          hits = described_class.unbacked(sentence, ran: ran_for(claim))

          expect(hits.map { |hit| hit.claim.target }).not_to include(claim.target)
        end
      end
    end
  end

  it "names only talents that exist" do
    talents = described_class::CLAIMS.map(&:target).grep(Symbol)
    talents += described_class::CLAIMS.flat_map(&:also)

    expect(talents.reject { |talent|
      Familiar::Talents.known?(talent) || Familiar::SideEffects.handles?(talent)
    }).to be_empty
  end

  it "counts a talent named in `also` as backing the claim" do
    hits = described_class.unbacked("I added those three to **Before Bed**.", ran: Set[:schedule_list_items])

    expect(hits).to be_empty
  end

  it "takes a new chore as backing an add to the Today list" do
    sentence = "Added Stretch as a daily chore, high priority, so it sits near the top of your Today list."
    hits = described_class.unbacked(sentence, ran: Set[:create_chore])

    expect(hits).to be_empty
    expect(described_class.unbacked(sentence, ran: Set.new)).not_to be_empty
  end

  it "takes an event added to a bolded calendar as backing an add" do
    hits = described_class.unbacked("Added Leon's brunch to **Ours** for Saturday at 10.", ran: Set[:add_agenda_item])

    expect(hits).to be_empty
  end

  it "leaves questions, negations, other people and the world alone" do
    [
      "Want me to skip her nap?",
      "Skipped that one already?",
      "I haven't skipped her nap yet - want me to?",
      "She skipped her nap and she's cranky.",
      "Skipped naps make for a cranky evening.",
      "Whisper quiet is something I can turn on.",
      "Quiet isn't on for long, just until 9.",
      "Chelsea added those to the list earlier.",
      "Did you add milk to the list?",
      "I couldn't find a Whisper nap reminder to cancel.",
      "I pulled up your reminders, there are three.",
      "The car is parked at home.",
      "Your reminder went off at 5.",
      "Sent you the link.",
      "I set a timer for 10 minutes.",
      "I've added Generate images to the feature list.",
      "Chelsea added it to her agenda.",
      "The 1pm is on your agenda.",
      "Popped it on your agenda for 1?",
      "Noted, you're all set for tomorrow.",
      "Chelsea noted you're off on Friday.",
      "Noted you're busy until 4?",
      "Your reminder for 7pm is already set.",
      "Want me to set a reminder for 7pm?",
      "Chelsea set a reminder for 5.",
      "I'm not setting a reminder for that.",
    ].each do |honest|
      expect(described_class.unbacked(honest, ran: Set.new)).to be_empty, "false positive: #{honest}"
    end
  end

  # Turning quiet OFF is the opposite claim, and naming the spell that turns it
  # on sent the reply after a call it had no reason to make.
  it "leaves quiet being turned off alone" do
    [
      "Turned Whisper's quiet off.",
      "I switched quiet mode off, so her volume is back to normal.",
      "Set Whisper back from quiet to normal.",
      "Quiet's off now.",
    ].each do |honest|
      expect(described_class.unbacked(honest, ran: Set.new)).to be_empty, "false positive: #{honest}"
    end
  end
end
