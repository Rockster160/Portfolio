require "rails_helper"

# Integration-style smoke over the whole Familiar pipeline as it actually runs in
# production: a user message goes through Familiar::Oracle::Turn (with a fake client
# standing in for OpenAI), the model's tool calls become a checkbox action, the
# user taps one row, and Familiar::ProposalExecutor does the tool-side work.
#
# No HTTP and no network — the client seam is injected.
RSpec.describe "Familiar end-to-end" do
  let(:user)  { FactoryBot.create(:user) }
  let(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)

    @side_effects = []
    side_effects  = @side_effects
    Familiar::Talents.register(
      name:        :e2e_log,
      summary:     "spec-only",
      description: "spec-only",
      args:        { name: { type: :string, required: true } },
      confirm:     ->(p, _) { { summary: "Log #{p[:name]}?", resolved: {} } },
      label:       ->(p, _) { p[:name].to_s },
      merge_key:   ->(p) { "e2e_log:#{p[:name]}" },
      merge_label: ->(p, n) { "#{n}× #{p[:name]}" },
      execute:     ->(p, _) {
        side_effects << p[:name]
        { name: p[:name] }
      },
      receipt:     ->(r, _) { "Logged #{r[:name]}" },
    )
  end

  def user_says(text)
    convo.messages.create!(
      user: user, direction: :outbound, state: :sent, body: text,
    )
  end

  it "turns tool calls into a checkbox action and executes only checked rows" do
    # The model replies with prose plus three calls: Coffee twice (which merge
    # on merge_key) and Walk once.
    client = FakeFamiliarClient.new([
      {
        text:       "You did a lot today.",
        tool_calls: [
          { name: :e2e_log, arguments: { "name" => "Coffee" } },
          { name: :e2e_log, arguments: { "name" => "Coffee" } },
          { name: :e2e_log, arguments: { "name" => "Walk" } },
        ],
      },
    ])

    Familiar::Oracle::Turn.run!(user_says("busy day"), client: client)

    reply = convo.messages.where(direction: :inbound).order(:created_at).last
    expect(reply.body).to eq("You did a lot today.")
    expect(reply.state).to eq("delivered")

    action = ConversationAction.find_by(message_id: reply.id)
    expect(action.buttons.length).to eq(2)

    coffee_row = action.buttons.find { |b| b["label"].include?("Coffee") }
    walk_row   = action.buttons.find { |b| b["label"].include?("Walk") }
    expect(coffee_row["count"]).to eq(2)
    expect(walk_row["count"]).to eq(1)

    # User taps only the Coffee row.
    action.apply_decision!(value: [coffee_row["id"]])
    Familiar::ProposalExecutor.perform(action.id)

    # Coffee executed twice (count=2), Walk was left unchecked → cancelled.
    expect(@side_effects).to eq(["Coffee", "Coffee"])
    action.reload
    expect(action.buttons.find { |b| b["id"] == coffee_row["id"] }["status"]).to eq("executed")
    expect(action.buttons.find { |b| b["id"] == walk_row["id"] }["status"]).to eq("cancelled")

    # The row is the receipt - it wears the talent's own words. Nothing is posted
    # under the card, because the card already says it.
    expect(action.buttons.find { |b| b["id"] == coffee_row["id"] }["receipt"]).to include("Coffee")
    expect(convo.messages.where("metadata->>'kind' = 'familiar_receipt'")).to be_empty
  end

  it "fires a silent talent immediately and keeps it out of the visible reply" do
    client = FakeFamiliarClient.new([
      {
        text:       "Oof, that's rough.",
        tool_calls: [{ name: :remember, arguments: { "fact" => "Today was a hard one." } }],
      },
    ])

    Familiar::Oracle::Turn.run!(user_says("today was hard"), client: client)

    expect(Lore.where(user: user).pluck(:content)).to include("Today was a hard one.")
    reply = convo.messages.where(direction: :inbound).order(:created_at).last
    expect(reply.body).to eq("Oof, that's rough.")
    expect(ConversationAction.find_by(message_id: reply.id)).to be_nil
  end

  it "reads context and answers from the round that saw it" do
    client = FakeFamiliarClient.new([
      { text: "One sec.", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
      { text: "Nothing left on your list." },
    ])

    Familiar::Oracle::Turn.run!(user_says("what's left today?"), client: client)

    # The lead-in is a first draft, not half the answer - only the round holding
    # the tool output gets to speak.
    reply = convo.messages.where(direction: :inbound).order(:created_at).last
    expect(reply.body).to eq("Nothing left on your list.")

    # The second round still carries the call and its output, which is what it
    # needed in order to answer at all.
    second = client.calls.last.input
    expect(second.pluck(:type)).to include(:function_call, :function_call_output)
    expect(second.any? { |i| i[:role] == :assistant && i[:content] == "One sec." }).to be(false)
  end

  it "falls back to an honest body when every tool call is discarded" do
    client = FakeFamiliarClient.new([
      { text: "", tool_calls: [{ name: :nonexistent_talent, arguments: { "foo" => "bar" } }] },
    ])

    Familiar::Oracle::Turn.run!(user_says("do the thing"), client: client)

    reply = convo.messages.where(direction: :inbound).order(:created_at).last
    expect(reply.body).to eq(Familiar::Oracle::Turn::FALLBACK_BODY)
  end

  it "marks the reply failed when the model errors" do
    client = FakeFamiliarClient.new([{ error: "rate limited" }])

    Familiar::Oracle::Turn.run!(user_says("hi"), client: client)

    reply = convo.messages.where(direction: :inbound).order(:created_at).last
    expect(reply.state).to eq("failed")
    # What the provider said goes on the row, not into the thread.
    expect(reply.body).to eq(Familiar::Oracle::Turn::FAILURE_BODY)
    expect(reply.metadata["error"]).to include("rate limited")
  end
end
