require "rails_helper"

# Familiar writing Arcana: a drafting session proposes a change, the person approves
# or rejects it on a card, and an approved one can be dispelled.
RSpec.describe Scribe do
  let(:user) { create(:user) }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let(:code) {
    <<~ARCANA
      bed = List.find("Before Bed")::List
      dishes = bed.add("Dish washer running/delay")::Boolean
    ARCANA
  }
  let(:more) { "#{code}fae = bed.add(\"Fae toys\")::Boolean\n" }
  let!(:spell) { user.spells.create!(name: "Before Bed Items", prophecy: "0 21 * * *", code: code) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(ScribeWorker).to receive(:perform_async)
    allow(SpellDraftCloseWorker).to receive(:perform_at)
  end

  def draft!(**attrs)
    SpellDraft.create!({ user: user, conversation: convo, request: "add Fae toys", status: :drafting }.merge(attrs))
  end

  def cards
    convo.messages.where("metadata->>'kind' = ?", Scribe::Card::KIND)
  end

  describe Scribe::Check do
    it "passes working code and refuses empty or unreadable code and a bad prophecy", :aggregate_failures do
      expect(described_class.call(user, code: code)[:errors]).to be_empty
      expect(described_class.call(user, code: " ")[:errors]).to include("There's no code.")
      expect(described_class.call(user, code: "this is not arcana at all")[:errors]).to include(/could be read/)
      expect(described_class.call(user, code: code, prophecy: "every so often")[:errors]).to include(/\AProphecy:/)
    end

    it "knows the person's own archetypes as classes, and nobody else's", :aggregate_failures do
      user.archetypes.create!(name: "Printer")
      found = "printer = Printer.find(\"Printer\")::Printer\nwarm = printer.warming?()::Boolean\n"

      expect(described_class.call(user, code: found)[:errors]).to be_empty
      expect(described_class.call(create(:user), code: found)[:errors]).to include(/Unknown class 'Printer'/)
    end
  end

  describe Scribe::Diff do
    it "marks the added line and folds the unchanged ones far from it" do
      before = (1..10).map { |n| "line#{n}" }.join("\n")
      after  = "#{before}\nline11"
      rows   = described_class.hunks(described_class.lines(before, after), context: 2)

      expect(rows).to eq([[:gap, 8], [:same, "line9"], [:same, "line10"], [:added, "line11"]])
    end
  end

  describe "a spell written for a build's branch" do
    let(:branch) {
      "#{File.read(Arcana::Validator.schema_path)}[Shelf]\n  #count(String:Item)::Numeric\n"
    }
    let(:shelf) {
      {
        action:  :create,
        name:    "Drink Stock",
        code:    "left = Shelf.count(\"Sprite\")::Numeric\n",
        summary: "Counts the Sprite.",
      }
    }

    it "uses what the branch adds, and waits for it to deploy to apply", :aggregate_failures do
      draft = draft!(branch_schema: branch)

      expect(described_class.propose!(draft, shelf)[:ok]).to be(true)
      expect { described_class.approve!(draft.reload) }.to raise_error(ArgumentError, /deployed/)
      expect(draft.reload).to be_status_proposed
      expect(user.spells.find_by(name: "Drink Stock")).to be_nil
    end

    it "is refused when drafted for no branch" do
      expect(described_class.propose!(draft!, shelf)[:errors]).to include(/Unknown class 'Shelf'/)
    end

    it "checks every draft in the session against the branch" do
      first = draft!(branch_schema: branch)

      expect(described_class.propose!(draft!(session_id: first.session_id), shelf)[:ok]).to be(true)
    end

    it "shows the session the branch's schema and tells it the change isn't live", :aggregate_failures do
      draft = draft!(branch_schema: branch)

      expect(Scribe::Drafter.new(draft, session: instance_double(Scribe::Session)).prompt).to(
        include("[Shelf]"),
      )
      expect(described_class.brief(draft)).to include("isn't deployed yet")
    end
  end

  describe ".propose!" do
    it "sends problems back to the session and posts nothing", :aggregate_failures do
      draft  = draft!
      result = described_class.propose!(draft, action: :update, spell_id: spell.id, code: "nope nope", summary: "x")

      expect(result[:ok]).to be(false)
      expect(result[:errors]).to be_present
      expect(draft.reload).to be_status_drafting
      expect(cards).to be_empty
    end

    it "keeps only the columns that change, and posts a card with the diff", :aggregate_failures do
      draft  = draft!
      result = described_class.propose!(
        draft,
        action: :update, spell_id: spell.id, name: "Before Bed Items", code: more, summary: "Adds Fae toys.",
      )

      expect(result[:ok]).to be(true)
      expect(draft.reload).to be_status_proposed
      expect(draft.proposal.keys).to eq(["code"])
      expect(cards.count).to eq(1)
      expect(Scribe::Card.wire(cards.last)[:diff_html]).to include("spell-draft-added").and include("Fae toys")
    end

    it "refuses an update that changes nothing" do
      result = described_class.propose!(draft!, action: :update, spell_id: spell.id, code: code, summary: "x")

      expect(result[:errors]).to include(/nothing changes/)
    end

    it "puts a revised proposal below the first and marks the first replaced" do
      draft = draft!
      described_class.propose!(draft, action: :update, spell_id: spell.id, code: more, summary: "one")
      described_class.propose!(draft, action: :update, spell_id: spell.id, prophecy: "0 20 * * *", summary: "two")

      expect(cards.order(:id).map { |card| card.metadata["superseded"] == true }).to eq([true, false])
    end

    describe "several spells from one session" do
      let(:watch_code) { "todo = List.find(\"Todo\")::List\nrm = todo.remove(\"Charge Phone\")::Boolean\n" }
      let!(:other) { user.spells.create!(name: "Watch Charging", attunement: "ios_charging", code: watch_code) }

      it "gives each spell a draft and a card of its own, in the same session", :aggregate_failures do
        draft = draft!
        first  = described_class.propose!(draft, action: :update, spell_id: spell.id, code: more, summary: "one")
        second = described_class.propose!(draft, action: :update, spell_id: other.id, enabled: false, summary: "two")
        made   = described_class.propose!(draft, action: :create, name: "Phone Unplugged", code: code, summary: "three")

        expect([first, second, made].pluck(:ok)).to eq([true, true, true])
        expect(first[:draft_id]).to eq(draft.id)
        expect(draft.family.order(:id).map(&:title)).to eq(["Before Bed Items", "Watch Charging", "Phone Unplugged"])
        expect(draft.family.pluck(:status).uniq).to eq(["proposed"])
        expect(cards.count).to eq(3)
        expect(cards.where("metadata->>'superseded' = 'true'")).to be_empty
      end

      it "revises the card for the spell it's about, whichever draft the session was opened for" do
        draft = draft!
        described_class.propose!(draft, action: :update, spell_id: spell.id, code: more, summary: "one")
        second = described_class.propose!(draft, action: :update, spell_id: other.id, enabled: false, summary: "two")
        again  = described_class.propose!(draft, action: :update, spell_id: other.id, prophecy: "0 8 * * *", summary: "two, again")

        expect(again[:draft_id]).to eq(second[:draft_id])
        expect(draft.family.count).to eq(2)
        expect(SpellDraft.find(second[:draft_id]).proposal).to eq("prophecy" => "0 8 * * *")
      end

      # The drafter passed the first spell's draft_id along with the second
      # spell's change, and the first spell's card became the second's.
      it "keeps another spell's card when it's named with the wrong draft_id", :aggregate_failures do
        draft = draft!
        described_class.propose!(draft, action: :update, spell_id: spell.id, code: more, summary: "one")
        second = described_class.propose!(
          draft,
          action:   :update,
          spell_id: other.id,
          enabled:  false,
          summary:  "two",
          draft_id: draft.id,
        )

        expect(second[:draft_id]).not_to eq(draft.id)
        expect(draft.reload.spell_id).to eq(spell.id)
        expect(draft.proposal).to eq("code" => more)
        expect(SpellDraft.find(second[:draft_id]).spell_id).to eq(other.id)
      end

      it "only closes the session once every change from it is settled", :aggregate_failures do
        draft = draft!
        described_class.propose!(draft, action: :update, spell_id: spell.id, code: more, summary: "one")
        sibling = SpellDraft.find(
          described_class.propose!(draft, action: :update, spell_id: other.id, enabled: false, summary: "two")[:draft_id],
        )
        forget = instance_double(Scribe::Session, forget!: { ok: true })
        allow(Scribe::Session).to receive(:new).with(draft.session_id).and_return(forget)
        described_class.reject!(draft)

        travel(3.days) { described_class.close!(draft.reload) }
        expect(forget).not_to have_received(:forget!)

        described_class.reject!(sibling)
        travel(3.days) { described_class.close!(sibling.reload) }
        expect(forget).to have_received(:forget!).once
        expect(draft.family.where(closed_at: nil)).to be_empty
      end
    end
  end

  describe "deciding" do
    def proposed(**args)
      draft = draft!
      described_class.propose!(draft, { summary: "the change" }.merge(args))
      draft.reload
    end

    it "applies an approved change, and a dispel puts the spell back", :aggregate_failures do
      draft = proposed(action: :update, spell_id: spell.id, code: more)

      described_class.approve!(draft)
      expect(spell.reload.code).to include("Fae toys")
      expect(draft.reload).to be_status_applied

      described_class.dispel!(draft)
      expect(spell.reload.code).not_to include("Fae toys")
      expect(draft.reload).to be_status_dispelled
    end

    it "opens a spell to Familiar", :aggregate_failures do
      draft = proposed(action: :update, spell_id: spell.id, familiar_enabled: true)

      described_class.approve!(draft)
      expect(spell.reload.familiar_enabled).to be(true)
      expect(Scribe::Card.columns(draft.reload)).to include(hash_including(label: "Familiar can run it", after: "Yes"))
    end

    it "makes a new spell, and a dispel archives it", :aggregate_failures do
      draft = proposed(action: :create, name: "Fae Toys Nightly", prophecy: "0 21 * * *", code: more)

      described_class.approve!(draft)
      made = user.spells.find_by(name: "Fae Toys Nightly")
      expect(made).to be_present
      expect(made.enabled).to be(true)

      described_class.dispel!(draft)
      expect(made.reload.archived_at).to be_present
    end

    it "archives a deleted spell, and a dispel brings it back" do
      draft = proposed(action: :delete, spell_id: spell.id)

      described_class.approve!(draft)
      expect(spell.reload.archived_at).to be_present

      described_class.dispel!(draft)
      expect(spell.reload.archived_at).to be_nil
    end

    it "refuses to apply over a spell edited since it was drafted" do
      draft = proposed(action: :update, spell_id: spell.id, code: more)
      spell.update!(prophecy: "0 22 * * *")

      expect { described_class.approve!(draft) }.to raise_error(ArgumentError, /changed since/)
      expect(spell.reload.code).not_to include("Fae toys")
    end

    it "changes nothing on a reject, and lets the session go the day after next" do
      draft = proposed(action: :update, spell_id: spell.id, code: more)

      travel_to(Time.zone.parse("2026-12-01 15:00 -07:00")) { described_class.reject!(draft) }

      expect(spell.reload.code).not_to include("Fae toys")
      expect(draft.reload.close_at.in_time_zone(user.timezone.to_s).strftime("%a %H:%M")).to eq("Thu 04:00")
    end
  end

  describe ".close!" do
    it "forgets the session once it's due, and not before", :aggregate_failures do
      draft = draft!(status: :rejected, close_at: 1.hour.from_now)
      forget = instance_double(Scribe::Session, forget!: { ok: true })
      allow(Scribe::Session).to receive(:new).with(draft.session_id).and_return(forget)

      described_class.close!(draft)
      expect(draft.reload.closed_at).to be_nil

      travel(2.hours) { described_class.close!(draft) }
      expect(draft.reload.closed_at).to be_present
    end

    it "starts a follow-up on a closed draft in a new session" do
      draft = draft!(status: :rejected, closed_at: 1.day.ago)
      was = draft.session_id

      described_class.follow_up!(draft, "actually do it")

      expect(draft.reload.session_id).not_to eq(was)
      expect(draft.closed_at).to be_nil
    end
  end

  # The session, played by a script of rounds: what the Mac agent would hand back.
  describe Scribe::Drafter do
    let(:session) { instance_double(Scribe::Session, open!: { resumed: false }, close: nil) }

    def call(id, name, **args)
      { id: id, name: name, arguments: args }
    end

    it "answers the session's calls until it replies, and its propose posts the card", :aggregate_failures do
      draft = draft!(spell: spell)
      allow(session).to receive(:say).and_return(kind: "calls", calls: [call("t1", "read_spell", id: spell.id)])
      answers = []
      allow(session).to receive(:answer) { |results|
        answers << results
        if answers.length == 1
          { kind: "calls", calls: [call("t2", "propose", action: "update", spell_id: spell.id, code: more, summary: "Adds Fae toys.")] }
        else
          { kind: "reply", text: "Done." }
        end
      }

      said = described_class.new(draft, session: session).run!("add Fae toys")

      expect(JSON.parse(answers.first.first[:output])["code"]).to eq(code)
      expect(JSON.parse(answers.last.first[:output])["ok"]).to be(true)
      expect(said).to eq("Done.")
      expect(draft.reload).to be_status_proposed
    end

    it "hands a session started over what came before" do
      draft = draft!(
        spell:       spell,
        status:      :rejected,
        summary:     "Adds Fae toys.",
        proposed_at: 1.day.ago,
        action:      :update,
        proposal:    { "code" => more },
      )
      allow(session).to receive(:say).and_return(kind: "reply", text: "What else?")

      described_class.new(draft, session: session).run!("also on Sundays")

      expect(session).to have_received(:say).with(a_string_including("You proposed").and(including("also on Sundays")))
    end
  end

  describe ScribeWorker do
    it "posts the session's question when it ends without a proposal" do
      draft = draft!
      allow(Scribe::Drafter).to receive(:run!).and_return("Which list do you mean?")

      described_class.new.perform(draft.id, "add it")

      expect(draft.reload).to be_status_asking
      note = convo.messages.where("metadata->>'kind' = ?", Scribe::Card::NOTE).last
      expect(note.body).to eq("Which list do you mean?")
    end

    it "asks nothing when the session ended on a card for another of its spells" do
      draft = draft!(spell: spell, status: :rejected, proposed_at: 1.day.ago, action: :update, proposal: { "code" => more })
      other = user.spells.create!(name: "Watch Charging", code: code)
      allow(Scribe::Drafter).to receive(:run!) {
        Scribe.propose!(draft, action: :update, spell_id: other.id, enabled: false, summary: "Turns it off.")
        "Done."
      }

      described_class.new.perform(draft.id, "turn off watch charging too")

      expect(convo.messages.where("metadata->>'kind' = ?", Scribe::Card::NOTE)).to be_empty
    end
  end

  describe "change_spell" do
    let(:talent) { Familiar::Talents[:change_spell] }
    let(:ctx) { Familiar::TalentContext.new(user, conversation: convo) }

    it "finds the spell they named and starts drafting, changing nothing yet", :aggregate_failures do
      args     = { request: "also add Fae toys", spell: "before bed items" }
      resolved = talent[:confirm].call(args, ctx)[:resolved]
      result   = talent[:execute].call(args.merge(resolved), ctx)

      draft = SpellDraft.find(result[:draft_id])
      expect(draft.spell).to eq(spell)
      expect(ScribeWorker).to have_received(:perform_async).with(draft.id, a_string_including("Before Bed Items"))
      expect(spell.reload.code).not_to include("Fae toys")
    end
  end

  describe ".hand_over!" do
    it "starts drafting against the spell named by id or by name in any case", :aggregate_failures do
      by_id   = described_class.hand_over!(user: user, conversation: convo, request: "add Fae toys", spell_words: spell.id.to_s)
      by_name = described_class.hand_over!(user: user, conversation: convo, request: "add Fae toys", spell_words: "BEFORE BED ITEMS")

      expect([by_id.spell, by_name.spell]).to eq([spell, spell])
      expect(ScribeWorker).to have_received(:perform_async).with(by_id.id, a_string_including("##{spell.id}"))
    end

    it "hands an unmatched name over as the hint, for the drafter to find or make" do
      draft = described_class.hand_over!(user: user, conversation: convo, request: "offer Gone", spell_words: "Whisper Offer")

      expect(draft.spell).to be_nil
      expect(ScribeWorker).to have_received(:perform_async).with(draft.id, a_string_including("\"Whisper Offer\""))
    end

    it "never finds an archived spell" do
      spell.update!(archived_at: Time.current)

      expect(described_class.find_spell(user, "Before Bed Items")).to be_nil
    end
  end
end
