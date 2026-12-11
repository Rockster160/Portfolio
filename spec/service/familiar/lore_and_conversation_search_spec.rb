require "rails_helper"

# The two ways back to something that isn't in front of Familiar.
#
# `search_lore` reaches what Familiar chose to KEEP, which is everything except
# standing preferences now that LORE_RECALL_LIMIT is gone.
# `search_conversations` reaches what was actually SAID, for the times nothing
# was kept because at the moment it was said it didn't look worth keeping.
RSpec.describe "Familiar recall" do
  let(:user)  { User.me }
  let(:other) { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

  def ctx = Familiar::TalentContext.new(user, conversation: convo)

  def answer(name, payload = {})
    Familiar::Oracle::Turn.resolve_talent(
      Familiar::Talents[name],
      { call_id: "call_1", name: name, arguments: payload },
      user: user, conversation: convo,
    )
  end

  before { Lore.where(user: [user, other]).destroy_all }

  describe "search_lore" do
    it "finds by tag, stash category or note text, narrows by severity, and only in their own pile", :aggregate_failures do
      packed = user.lore.create!(
        kind: :concept, content: "Forgot the sleeping bags on the last camping trip.",
        tags: %w[camping gear], severity: 20,
      )
      user.lore.create!(kind: :concept, content: "The boiler needs bleeding.", tags: %w[house])
      other.lore.create!(kind: :concept, content: "their private camping thought", tags: %w[camping])
      held = user.lore.create!(kind: :stash, content: "chase the invoice", category: :work)
      thread = user.lore.create!(kind: :stash, content: "that garden thing")
      thread.notes.create!(body: "hydroponics might be the answer")
      heavy = user.lore.create!(kind: :followup, content: "mum's surgery next week", severity: 80, tags: %w[family])
      user.lore.create!(kind: :concept, content: "family likes board games", severity: 5, tags: %w[family])

      out = answer(:search_lore, { tags: "camping" })
      expect(out[:total]).to eq(1)
      expect(out[:lore].join(" ")).to include("##{packed.id}", "sleeping bags")

      # A category matches the same term, so the caller needn't know which field holds it.
      expect(answer(:search_lore, { tags: "work" })[:lore].join(" ")).to include("##{held.id}")
      expect(answer(:search_lore, { query: "hydroponics" })[:lore].join(" ")).to include("##{thread.id}")

      out = answer(:search_lore, { tags: "family", min_severity: 50 })
      expect(out[:showing]).to eq(1)
      expect(out[:lore].join(" ")).to include("##{heavy.id}")
    end

    # A fact mentioned once and never repeated sorts last by priority, and is
    # exactly the shape of lore worth keeping, so no row cap may drop it.
    it "reaches never-reinforced lore beneath many reinforced rows" do
      35.times { |i| user.lore.create!(kind: :preference, content: "filler preference #{i}", priority: 50) }
      once = user.lore.create!(kind: :concept, content: "Pharmacy shuts early on Sundays.", priority: 0)

      out = answer(:search_lore, { query: "pharmacy" })

      expect(out[:lore].join(" ")).to include("##{once.id}")
    end

    it "hands back what labeled lore says, not only its label" do
      user.lore.create!(
        kind: :followup, summary: "Gulliver count", severity: 10,
        content: "Rocco is tracking a running count for rescuing Gulliver, and nine rescues are left " \
                 "after he said he had rescued him once out of ten.",
      )

      out = answer(:search_lore, { query: "Gulliver" })

      expect(out[:lore].join(" ")).to include("Gulliver count", "nine rescues are left")
    end

    it "finds a row by the words it holds when the query also has words it doesn't", :aggregate_failures do
      count = user.lore.create!(kind: :followup, content: "Nine Gulliver rescues are left out of ten.")
      rescue_only = user.lore.create!(kind: :concept, content: "Two cat rescues at the shelter this year.")
      user.lore.create!(kind: :concept, content: "The boiler needs bleeding.")

      out = answer(:search_lore, { query: "Gulliver rescues count logged" })

      expect(out[:lore].first).to include("##{count.id}")
      expect(out[:lore].join(" ")).to include("##{rescue_only.id}")
      expect(out[:lore].join(" ")).not_to include("boiler")
      expect(answer(:search_lore, { query: "Gulliver rescues" })[:total]).to eq(1)
    end
  end

  describe "search_conversations" do
    def say(body, direction: :outbound, at: Time.current, meta: {}, thread: convo)
      thread.messages.create!(
        user: user, direction: direction, state: :delivered,
        body: body, metadata: meta, created_at: at,
      )
    end

    it "finds what they said and hands back enough to answer from" do
      say("I need to pick my cousins up from the airport on the 14th", at: 3.days.ago)
      say("what's for dinner", at: 2.days.ago)

      out = answer(:search_conversations, { query: "airport" })

      expect(out[:total]).to eq(1)
      expect(out[:messages].first).to include("cousins", "airport", user.first_name)
    end

    # A quick-action seed is not something the person wrote. Returning them is
    # how "what did I say about the airport" comes back with prompts nobody
    # typed.
    it "skips hidden seeds, receipt chips and lookout-fired posts" do
      say("real airport message")
      say("hidden airport seed", meta: { "hidden" => true, "kind" => "familiar_invocation" })
      say("airport chip", direction: :inbound, meta: { "kind" => "familiar_activity" })
      say("airport lookout", direction: :inbound, meta: { "kind" => "familiar", "source" => "lookout" })

      out = answer(:search_conversations, { query: "airport" })

      expect(out[:total]).to eq(1)
      expect(out[:messages].first).to include("real airport message")
    end

    it "stays in this thread by default and reaches all of theirs on request" do
      moss = user.conversations.create!(mode: :familiar, name: "Moss", last_message_at: Time.current)
      say("the greenhouse rewire", thread: moss)

      expect(answer(:search_conversations, { query: "greenhouse" })[:total]).to eq(0)

      out = answer(:search_conversations, { query: "greenhouse", scope: "all" })
      expect(out[:total]).to eq(1)
      expect(out[:messages].first).to include("Moss")
    end

    it "never reaches another person's threads" do
      theirs = other.conversations.create!(mode: :familiar, name: "Eve", last_message_at: Time.current)
      theirs.messages.create!(
        user: other, direction: :outbound, state: :delivered, body: "my own airport plans",
      )

      out = answer(:search_conversations, { query: "airport", scope: "all" })

      expect(out[:total]).to eq(0)
    end

    it "requires every word and narrows by days", :aggregate_failures do
      say("airport run", at: 40.days.ago)
      say("the airport on Tuesday")
      say("the airport on Friday")

      expect(answer(:search_conversations, { query: "airport" })[:total]).to eq(3)
      expect(answer(:search_conversations, { query: "airport", days: 7 })[:total]).to eq(2)
      expect(answer(:search_conversations, { query: "airport Tuesday" })[:total]).to eq(1)
    end
  end
end
