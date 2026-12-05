require "rails_helper"

# Buddy writing Jil: a drafting session proposes a change, the person approves
# or rejects it on a card, and an approved one can be undone.
RSpec.describe JilDrafts do
  let(:user) { create(:user) }
  let!(:convo) {
    user.byte_conversations.create!(mode: :buddy, name: "Byte", last_message_at: Time.current)
  }
  let(:code) {
    <<~JIL
      bed = List.find("Before Bed")::List
      dishes = bed.add("Dish washer running/delay")::Boolean
    JIL
  }
  let(:more) { "#{code}fae = bed.add(\"Fae toys\")::Boolean\n" }
  let!(:task) { user.tasks.create!(name: "Before Bed Items", cron: "0 21 * * *", code: code) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_byte)
    allow(JilDraftWorker).to receive(:perform_async)
    allow(JilDraftCloseWorker).to receive(:perform_at)
  end

  def draft!(**attrs)
    JilDraft.create!({ user: user, byte_conversation: convo, request: "add Fae toys", status: :drafting }.merge(attrs))
  end

  def cards
    convo.byte_messages.where("metadata->>'kind' = ?", JilDrafts::Card::KIND)
  end

  describe JilDrafts::Check do
    it "passes working code and refuses empty or unreadable code and a bad cron", :aggregate_failures do
      expect(described_class.call(user, code: code)[:errors]).to be_empty
      expect(described_class.call(user, code: " ")[:errors]).to include("There's no code.")
      expect(described_class.call(user, code: "this is not jil at all")[:errors]).to include(/could be read/)
      expect(described_class.call(user, code: code, cron: "every so often")[:errors]).to include(/\ACron:/)
    end
  end

  describe JilDrafts::Diff do
    it "marks the added line and folds the unchanged ones far from it" do
      before = (1..10).map { |n| "line#{n}" }.join("\n")
      after  = "#{before}\nline11"
      rows   = described_class.hunks(described_class.lines(before, after), context: 2)

      expect(rows).to eq([[:gap, 8], [:same, "line9"], [:same, "line10"], [:added, "line11"]])
    end
  end

  describe "a task written for a build's branch" do
    let(:branch) {
      "#{File.read(Jil::Validator.schema_path)}[Shelf]\n  #count(String:Item)::Numeric\n"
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
      expect(user.tasks.find_by(name: "Drink Stock")).to be_nil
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

      expect(JilDrafts::Drafter.new(draft, session: instance_double(JilDrafts::Session)).prompt).to(
        include("[Shelf]"),
      )
      expect(described_class.brief(draft)).to include("isn't deployed yet")
    end
  end

  describe ".propose!" do
    it "sends problems back to the session and posts nothing", :aggregate_failures do
      draft  = draft!
      result = described_class.propose!(draft, action: :update, task_id: task.id, code: "nope nope", summary: "x")

      expect(result[:ok]).to be(false)
      expect(result[:errors]).to be_present
      expect(draft.reload).to be_status_drafting
      expect(cards).to be_empty
    end

    it "keeps only the columns that change, and posts a card with the diff", :aggregate_failures do
      draft  = draft!
      result = described_class.propose!(
        draft,
        action: :update, task_id: task.id, name: "Before Bed Items", code: more, summary: "Adds Fae toys.",
      )

      expect(result[:ok]).to be(true)
      expect(draft.reload).to be_status_proposed
      expect(draft.proposal.keys).to eq(["code"])
      expect(cards.count).to eq(1)
      expect(JilDrafts::Card.wire(cards.last)[:diff_html]).to include("jd-added").and include("Fae toys")
    end

    it "refuses an update that changes nothing" do
      result = described_class.propose!(draft!, action: :update, task_id: task.id, code: code, summary: "x")

      expect(result[:errors]).to include(/nothing changes/)
    end

    it "puts a revised proposal below the first and marks the first replaced" do
      draft = draft!
      described_class.propose!(draft, action: :update, task_id: task.id, code: more, summary: "one")
      described_class.propose!(draft, action: :update, task_id: task.id, cron: "0 20 * * *", summary: "two")

      expect(cards.order(:id).map { |card| card.metadata["superseded"] == true }).to eq([true, false])
    end

    describe "several tasks from one session" do
      let(:watch_code) { "todo = List.find(\"Todo\")::List\nrm = todo.remove(\"Charge Phone\")::Boolean\n" }
      let!(:other) { user.tasks.create!(name: "Watch Charging", listener: "ios_charging", code: watch_code) }

      it "gives each task a draft and a card of its own, in the same session", :aggregate_failures do
        draft = draft!
        first  = described_class.propose!(draft, action: :update, task_id: task.id, code: more, summary: "one")
        second = described_class.propose!(draft, action: :update, task_id: other.id, enabled: false, summary: "two")
        made   = described_class.propose!(draft, action: :create, name: "Phone Unplugged", code: code, summary: "three")

        expect([first, second, made].pluck(:ok)).to eq([true, true, true])
        expect(first[:draft_id]).to eq(draft.id)
        expect(draft.family.order(:id).map(&:title)).to eq(["Before Bed Items", "Watch Charging", "Phone Unplugged"])
        expect(draft.family.pluck(:status).uniq).to eq(["proposed"])
        expect(cards.count).to eq(3)
        expect(cards.where("metadata->>'superseded' = 'true'")).to be_empty
      end

      it "revises the card for the task it's about, whichever draft the session was opened for" do
        draft = draft!
        described_class.propose!(draft, action: :update, task_id: task.id, code: more, summary: "one")
        second = described_class.propose!(draft, action: :update, task_id: other.id, enabled: false, summary: "two")
        again  = described_class.propose!(draft, action: :update, task_id: other.id, cron: "0 8 * * *", summary: "two, again")

        expect(again[:draft_id]).to eq(second[:draft_id])
        expect(draft.family.count).to eq(2)
        expect(JilDraft.find(second[:draft_id]).proposal).to eq("cron" => "0 8 * * *")
      end

      it "only closes the session once every change from it is settled", :aggregate_failures do
        draft = draft!
        described_class.propose!(draft, action: :update, task_id: task.id, code: more, summary: "one")
        sibling = JilDraft.find(
          described_class.propose!(draft, action: :update, task_id: other.id, enabled: false, summary: "two")[:draft_id],
        )
        forget = instance_double(JilDrafts::Session, forget!: { ok: true })
        allow(JilDrafts::Session).to receive(:new).with(draft.session_id).and_return(forget)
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

    it "applies an approved change, and undo puts the task back", :aggregate_failures do
      draft = proposed(action: :update, task_id: task.id, code: more)

      described_class.approve!(draft)
      expect(task.reload.code).to include("Fae toys")
      expect(draft.reload).to be_status_applied

      described_class.undo!(draft)
      expect(task.reload.code).not_to include("Fae toys")
      expect(draft.reload).to be_status_undone
    end

    it "makes a new task, and undo archives it", :aggregate_failures do
      draft = proposed(action: :create, name: "Fae Toys Nightly", cron: "0 21 * * *", code: more)

      described_class.approve!(draft)
      made = user.tasks.find_by(name: "Fae Toys Nightly")
      expect(made).to be_present
      expect(made.enabled).to be(true)

      described_class.undo!(draft)
      expect(made.reload.archived_at).to be_present
    end

    it "archives a deleted task, and undo brings it back" do
      draft = proposed(action: :delete, task_id: task.id)

      described_class.approve!(draft)
      expect(task.reload.archived_at).to be_present

      described_class.undo!(draft)
      expect(task.reload.archived_at).to be_nil
    end

    it "refuses to apply over a task edited since it was drafted" do
      draft = proposed(action: :update, task_id: task.id, code: more)
      task.update!(cron: "0 22 * * *")

      expect { described_class.approve!(draft) }.to raise_error(ArgumentError, /changed since/)
      expect(task.reload.code).not_to include("Fae toys")
    end

    it "changes nothing on a reject, and lets the session go the day after next" do
      draft = proposed(action: :update, task_id: task.id, code: more)

      travel_to(Time.zone.parse("2026-12-01 15:00 -07:00")) { described_class.reject!(draft) }

      expect(task.reload.code).not_to include("Fae toys")
      expect(draft.reload.close_at.in_time_zone(user.timezone.to_s).strftime("%a %H:%M")).to eq("Thu 04:00")
    end
  end

  describe ".close!" do
    it "forgets the session once it's due, and not before", :aggregate_failures do
      draft = draft!(status: :rejected, close_at: 1.hour.from_now)
      forget = instance_double(JilDrafts::Session, forget!: { ok: true })
      allow(JilDrafts::Session).to receive(:new).with(draft.session_id).and_return(forget)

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

  # The session, played by a script of rounds: what Byte would hand back.
  describe JilDrafts::Drafter do
    let(:session) { instance_double(JilDrafts::Session, open!: { resumed: false }, close: nil) }

    def call(id, name, **args)
      { id: id, name: name, arguments: args }
    end

    it "answers the session's calls until it replies, and its propose posts the card", :aggregate_failures do
      draft = draft!(task: task)
      allow(session).to receive(:say).and_return(kind: "calls", calls: [call("t1", "read_task", id: task.id)])
      answers = []
      allow(session).to receive(:answer) { |results|
        answers << results
        if answers.length == 1
          { kind: "calls", calls: [call("t2", "propose", action: "update", task_id: task.id, code: more, summary: "Adds Fae toys.")] }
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
        task:        task,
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

  describe JilDraftWorker do
    it "posts the session's question when it ends without a proposal" do
      draft = draft!
      allow(JilDrafts::Drafter).to receive(:run!).and_return("Which list do you mean?")

      described_class.new.perform(draft.id, "add it")

      expect(draft.reload).to be_status_asking
      note = convo.byte_messages.where("metadata->>'kind' = ?", JilDrafts::Card::NOTE).last
      expect(note.body).to eq("Which list do you mean?")
    end

    it "asks nothing when the session ended on a card for another of its tasks" do
      draft = draft!(task: task, status: :rejected, proposed_at: 1.day.ago, action: :update, proposal: { "code" => more })
      other = user.tasks.create!(name: "Watch Charging", code: code)
      allow(JilDrafts::Drafter).to receive(:run!) {
        JilDrafts.propose!(draft, action: :update, task_id: other.id, enabled: false, summary: "Turns it off.")
        "Done."
      }

      described_class.new.perform(draft.id, "turn off watch charging too")

      expect(convo.byte_messages.where("metadata->>'kind' = ?", JilDrafts::Card::NOTE)).to be_empty
    end
  end

  describe "change_jil_task" do
    let(:tool) { Buddy::Tools[:change_jil_task] }
    let(:ctx) { Buddy::ToolContext.new(user, conversation: convo) }

    it "finds the task they named and starts drafting, changing nothing yet", :aggregate_failures do
      args     = { request: "also add Fae toys", task: "before bed items" }
      resolved = tool[:confirm].call(args, ctx)[:resolved]
      result   = tool[:execute].call(args.merge(resolved), ctx)

      draft = JilDraft.find(result[:draft_id])
      expect(draft.task).to eq(task)
      expect(JilDraftWorker).to have_received(:perform_async).with(draft.id, a_string_including("Before Bed Items"))
      expect(task.reload.code).not_to include("Fae toys")
    end
  end

  describe ".hand_over!" do
    it "starts drafting against the task named by id or by name in any case", :aggregate_failures do
      by_id   = described_class.hand_over!(user: user, conversation: convo, request: "add Fae toys", task_words: task.id.to_s)
      by_name = described_class.hand_over!(user: user, conversation: convo, request: "add Fae toys", task_words: "BEFORE BED ITEMS")

      expect([by_id.task, by_name.task]).to eq([task, task])
      expect(JilDraftWorker).to have_received(:perform_async).with(by_id.id, a_string_including("##{task.id}"))
    end

    it "hands an unmatched name over as the hint, for the drafter to find or make" do
      draft = described_class.hand_over!(user: user, conversation: convo, request: "offer Gone", task_words: "Whisper Offer")

      expect(draft.task).to be_nil
      expect(JilDraftWorker).to have_received(:perform_async).with(draft.id, a_string_including("\"Whisper Offer\""))
    end

    it "never finds an archived task" do
      task.update!(archived_at: Time.current)

      expect(described_class.find_task(user, "Before Bed Items")).to be_nil
    end
  end
end
