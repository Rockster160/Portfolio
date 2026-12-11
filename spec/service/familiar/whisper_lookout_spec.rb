require "rails_helper"

# "Tell me when Whisper wakes up," asked by someone who isn't the one who logs
# Whisper's events.
#
# Every one of her events is an ActionEvent on the OWNER's account, and
# LookoutMatcher only looks at lookouts belonging to the user whose invocation fired,
# so the lookout is owned by him and tells the asker through notify_user.
RSpec.describe "Familiar keeping a lookout for Whisper" do
  let(:rocco) { create(:user) }
  let(:eve)   { create(:user, username: "Eve") }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
  let!(:rocco_convo) { Conversation.create!(user: rocco, mode: :familiar, name: "Byte") }
  let!(:eve_convo) { Conversation.create!(user: eve, mode: :familiar, name: "Suki") }
  let(:talent) { Familiar::Talents[:remind_when] }

  before do
    # ChoreHousehold auto-adds its owner (rocco) as a manager member.
    ChoreHouseholdMembership.create!(chore_household: household, user: eve, role: :member)
    rocco.update!(chore_household_id: household.id)
    eve.update!(chore_household_id: household.id)

    # Whisper is the owner's dog wherever this runs, the same way her state
    # crystal and her spells are his.
    allow(User).to receive(:me).and_return(rocco)
    allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
    allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
  end

  def set_lookout(user, conversation, target, **extra)
    ctx     = Familiar::TalentContext.new(user, conversation: conversation)
    payload = { text: "🐶 Whisper's up!", when: :whisper, target: target }.merge(extra)
    confirm = talent[:confirm].call(payload, ctx)
    result  = talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
    [Lookout.last, confirm, result]
  end

  describe "who the lookout belongs to" do
    it "owns it by the person whose events they are, and tells the one who asked" do
      lookout, = set_lookout(eve, eve_convo, "up")

      expect(lookout.user).to eq(rocco)          # so the invocation actually reaches it
      expect(lookout.notify_user).to eq(eve)     # and she's still the one told
      expect(lookout.invoked_scope).to eq("event")
      expect(lookout.attunement).to eq("event:action::added name::Whisper notes::Up")
    end

    it "is an ordinary self-lookout when the owner sets it himself" do
      lookout, = set_lookout(rocco, rocco_convo, "up")

      expect(lookout.user).to eq(rocco)
      expect(lookout.notify_user).to be_nil
    end

    it "refuses someone outside the house" do
      stranger = create(:user)
      ctx = Familiar::TalentContext.new(stranger, conversation: Conversation.create!(user: stranger, mode: :familiar, name: "B"))

      expect { talent[:confirm].call({ text: "x", when: :whisper, target: "up" }, ctx) }
        .to raise_error(/isn't in your house/)
    end
  end

  describe "which state" do
    it "maps each state, and the words people use for it, to its event note", :aggregate_failures do
      {
        "up"            => "Up",
        "nap"           => "Nap",
        "bedtime"       => "Sleep",
        "home"          => "Home",
        "out"           => "Gone",
        "wakes up"      => "Up",
        "naptime"       => "Nap",
        "comes home"    => "Home",
        "for the night" => "Sleep",
        "overnight"     => "Sleep",
      }.each { |target, notes|
        expect(set_lookout(eve, eve_convo, target).first.attunement).to end_with("notes::#{notes}"), target
      }
    end

    # "Down" or "bed" is a nap as often as bedtime, and guessing silently sets
    # a lookout that fires at the wrong end of the day. "nap" and "bedtime",
    # the answers it asks for, resolve above.
    it "asks which one rather than guessing at a word that could be either", :aggregate_failures do
      ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)

      ["down", "goes down", "sleep", "asleep", "goes to sleep", "bed", "goes to bed"].each { |word|
        expect { talent[:confirm].call({ text: "x", when: :whisper, target: word }, ctx) }
          .to raise_error(/bedtime/), word
      }
    end

    it "lists the real states when handed something else" do
      ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)

      expect { talent[:confirm].call({ text: "x", when: :whisper, target: "hungry" }, ctx) }
        .to raise_error(/up, nap, bedtime, home, out/)
    end
  end

  # Every one of her events is named "Whisper" and only the notes say which.
  describe "what it matches" do
    it "fires on her waking up and nothing else she does" do
      lookout, = set_lookout(eve, eve_convo, "up")

      expect(lookout.matches?(action: "added", name: "Whisper", notes: "Up")).to be(true)
      expect(lookout.matches?(action: "added", name: "Whisper", notes: "Nap")).to be(false)
      expect(lookout.matches?(action: "added", name: "Whisper", notes: "1")).to be(false)
      expect(lookout.matches?(action: "added", name: "Whisper", notes: "Fed")).to be(false)
      expect(lookout.matches?(action: "removed", name: "Whisper", notes: "Up")).to be(false)
    end
  end

  describe "end to end, off a real event" do
    it "reaches her when he logs Whisper getting up" do
      set_lookout(eve, eve_convo, "up")

      event = rocco.action_events.create!(name: "Whisper", notes: "Up", timestamp: Time.current)
      Arcana.invoke(rocco, :event, event.with_arcana_attrs(action: :added))

      relay = FamiliarRelay.last
      expect(relay).to be_present
      expect(relay.from_user).to eq(rocco)
      expect(relay.to_user).to eq(eve)
      expect(relay.body).to include("Whisper's up!")
    end

    it "stays quiet when she does something else" do
      set_lookout(eve, eve_convo, "up")

      event = rocco.action_events.create!(name: "Whisper", notes: "Fed", timestamp: Time.current)
      expect {
        Arcana.invoke(rocco, :event, event.with_arcana_attrs(action: :added))
      }.not_to change(FamiliarRelay, :count)
    end
  end

  # The alarm talent shares LookoutCondition::CONDITIONS, so "wake me when the puppy
  # gets up" comes along for free.
  describe "the alarm talent" do
    it "hangs an alarm off the same condition" do
      ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)
      confirm = Familiar::Talents[:alarm][:confirm].call(
        { label: "Puppy's up", when: :whisper, target: "up" }, ctx
      )

      expect(confirm[:resolved][:invoked_scope]).to eq("event")
      expect(confirm[:resolved][:attunement]).to eq("event:action::added name::Whisper notes::Up")
    end
  end
end
