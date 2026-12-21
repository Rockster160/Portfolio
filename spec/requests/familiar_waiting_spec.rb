require "rails_helper"

# The questions still waiting on an answer: the count in the header, and the
# cards on the screen it opens.
RSpec.describe "Familiar questions waiting", type: :request do
  let(:user) { User.me }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Kitchen") }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(WebPushNotifications).to receive(:send_to)
  end

  def say!(body, direction: :outbound, thread: convo, **metadata)
    thread.messages.create!(user: user, direction: direction, state: :delivered, body: body, metadata: metadata)
  end

  def checklist!(statuses, thread: convo, **attrs)
    message = say!("Want these?", direction: :inbound, thread: thread, kind: :familiar_reply)
    rows = statuses.each_with_index.map { |status, i|
      { "id" => i + 1, "label" => "Row #{i + 1}", "talent_name" => "complete_chore", "status" => status.to_s }
    }
    action = ConversationAction.create!({
      user: user, conversation: thread, message: message, kind: :custom, multi_select: true,
      talent_name: "familiar_proposals", buttons: rows, never_expires: true
    }.merge(attrs))
    message.update!(metadata: message.metadata.merge(
      "talent_name" => "familiar_proposals", "action_request_id" => action.request_id,
      "action_state" => "pending", "multi_select" => true, "buttons" => rows
    ))
    action
  end

  def form!
    Familiar::FormAction.post!(
      user: user, conversation: convo, talent: Familiar::Talents[:ask_me], payload: { question: "Dinner?", var: "dinner" },
    )
  end

  def summons_form!
    summons = user.summonses.create!(
      question: "How did you sleep?", options: [{ type: :text, question: "Hours" }],
    )
    Familiar::FormAction.post!(
      user: user, conversation: convo, talent: Familiar::Talents[:answer_summons], payload: { id: summons.id, answers: {} },
    )
  end

  def items
    get familiar_waiting_path
    response.parsed_body["items"]
  end

  def waiting_ids
    items.map { |item| item["message"]["id"] }
  end

  describe "what counts" do
    before { sign_in(user) }

    it "lists open questions from every thread, oldest first", :aggregate_failures do
      other = user.conversations.create!(mode: :claude, name: "Code")
      asked = ConversationAction.create_request!(
        user: user, conversation: other, kind: :question, title: "Which?", buttons: [{ label: "A", value: "a" }],
      )
      proposal = checklist!([:executed, :pending])
      form = form!

      expect(waiting_ids).to eq([asked, proposal, form].map(&:message_id))
      expect(items.first).to include("conversation_id" => other.id, "thread" => "Code")

      get familiar_waiting_path, params: { count_only: 1 }
      expect(response.parsed_body).to eq("count" => 3)
    end

    it "leaves out what isn't waiting on an answer" do
      checklist!([:executed])
      checklist!([:pending], expires_at: 1.minute.ago)
      checklist!([:pending], state: :decided)
      checklist!([:pending], talent_input: { "list_id" => 1 })
      say!("Just a reply", direction: :inbound)

      expect(waiting_ids).to be_empty
    end

    it "leaves out threads that never ask for attention" do
      muted = user.conversations.create!(mode: :familiar, metadata: { "muted" => true })
      hearth = user.conversations.create!(mode: :familiar, metadata: { "hearth" => true })
      archived = user.conversations.create!(mode: :familiar, archived: true)
      [muted, hearth, archived].each { |thread| checklist!([:pending], thread: thread) }

      expect(waiting_ids).to be_empty
    end

    it "shows a script and a spell draft only while they wait to be approved", :aggregate_failures do
      script = ProductionScript.create!(user: user, title: "Fix it", code: "1", commit_sha: "abc1234", edited_by: :mini)
      draft = SpellDraft.create!(user: user, conversation: convo, request: "toys", status: :proposed)
      script_card = say!("Fix it", direction: :inbound, kind: "production_script", production_script_id: script.id)
      draft_card = say!("Toys", direction: :inbound, kind: "spell_draft", spell_draft_id: draft.id)

      expect(waiting_ids).to include(script_card.id, draft_card.id)

      script.update!(status: :skipped)
      draft.update!(status: :rejected)
      expect(waiting_ids & [script_card.id, draft_card.id]).to be_empty
    end

    it "keeps other people's questions out" do
      other = create(:user)
      thread = other.conversations.create!(mode: :familiar)
      ConversationAction.create_request!(user: other, conversation: thread, kind: :question, buttons: [])

      expect(waiting_ids).to be_empty
    end
  end

  describe "the messages either side" do
    before { sign_in(user) }

    it "gives the ones a person would read, past receipts and hidden rows", :aggregate_failures do
      say!("Long before")
      say!("What's for dinner?")
      say!("Logged ✓", direction: :inbound, kind: :familiar_activity)
      checklist!([:pending])
      say!("seed", hidden: true)
      say!("Back in a bit")

      item = items.first
      expect(item["before"]).to include("text" => "What's for dinner?", "direction" => "outbound")
      expect(item["after"]).to include("text" => "Back in a bit")
    end

    it "has none past the end of a thread" do
      checklist!([:pending])
      expect(items.first).to include("before" => nil, "after" => nil)
    end
  end

  describe "skipping" do
    before { sign_in(user) }

    def skip!(action)
      post conversation_action_dismiss_path(request_id: action.request_id)
    end

    it "settles a checklist, keeping what already ran", :aggregate_failures do
      action = checklist!([:executed, :pending])
      expect(items.first["skip_id"]).to eq(action.request_id)

      skip!(action)

      expect(response).to have_http_status(:ok)
      expect(action.message.reload.metadata["buttons"].pluck("status")).to eq(["executed", "cancelled"])
      expect(action.reload).to be_aborted
      expect(waiting_ids).to be_empty
    end

    it "settles a form that has no Skip of its own", :aggregate_failures do
      action = form!
      expect(items.first["skip_id"]).to eq(action.request_id)

      skip!(action)

      expect(action.message.reload.metadata["form"]).to include("status" => "submitted", "receipt" => "Skipped ✓")
      expect(waiting_ids).to be_empty
    end

    it "says so under a message's buttons" do
      Familiar::MessageButtons.send!(
        owner: user, users: [user], key: "door", text: "Open!", buttons: [{ label: "Close", invoke: "door" }],
      )
      action = ConversationAction.find_by(talent_name: Familiar::MessageButtons::TALENT_NAME)

      skip!(action)

      expect(action.message.reload.metadata["buttons_outcome"]).to eq("Skipped")
    end

    it "leaves it to a card that can already say no", :aggregate_failures do
      summons_form!
      ConversationAction.create_request!(user: user, conversation: convo, kind: :permission, buttons: [])

      expect(items.size).to eq(2)
      expect(items.pluck("skip_id")).to all(be_nil)
    end
  end

  it "is closed to an account without Familiar" do
    sign_in(create(:user))
    get familiar_waiting_path
    expect(response).to have_http_status(:forbidden)
  end
end
