require "rails_helper"

# A lookout can be an Arcana attunement string, matched by the same code a spell
# uses, which brings nested paths, regex and ANY along with it.
RSpec.describe "Familiar custom attunements" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:talent) { Familiar::Talents[:remind_when] }
  # The attunement below names this list, and a lookout pointed at a list nobody has
  # is refused now (see Familiar::AttunementTargets).
  let!(:list)  {
    List.create!(name: "Claude").tap { |l| UserList.create!(user: user, list: l, is_owner: true) }
  }

  def ctx
    Familiar::TalentContext.new(user, conversation: convo)
  end

  def set!(attunement, text: "milk landed", phrase: "when something is added to the Claude list")
    args    = { text: text, when: "custom", attunement: attunement, when_phrase: phrase }
    confirm = talent[:confirm].call(args, ctx)
    talent[:execute].call(args.merge(confirm[:resolved]), ctx)
  end

  def item_payload(list_name:, action: "added", name: "Milk")
    { "name" => name, "action" => action, "list" => { "id" => 7, "name" => list_name } }
  end

  describe "watching a list" do
    it "fires on an addition to the named list only", :aggregate_failures do
      set!("item:action:added item:list:name:/^Claude$/")
      lookout = Lookout.last

      expect(lookout.matches?(item_payload(list_name: "Claude"))).to be(true)
      expect(lookout.matches?(item_payload(list_name: "Shopping"))).to be(false)
      expect(lookout.matches?(item_payload(list_name: "Claude", action: "removed"))).to be(false)
    end

    # The reason the match hash couldn't do this: it compares top-level keys,
    # and the list is nested.
    it "reaches a nested payload key the match hash never could" do
      set!("item:list:id:7")

      expect(Lookout.last.matches?(item_payload(list_name: "Anything"))).to be(true)
    end

    # Values are case-insensitive SUBSTRINGS, which is the trap the guide warns
    # about - an unanchored name matches a longer one too.
    it "matches a longer name unless the attunement anchors it" do
      set!("item:list:name:Claude")

      expect(Lookout.last.matches?(item_payload(list_name: "Claude Notes"))).to be(true)
    end
  end

  describe "refusing one that could never fire" do
    it "rejects a scope nothing has ever invoked, or an empty attunement" do
      expect { set!("sparkle:action:added") }.to raise_error(/sparkle/)
      expect { set!("") }.to raise_error(/attunement/)
    end

    it "refuses to store one past the talent either" do
      lookout = Lookout.new(
        user: user, conversation: convo, body: "x",
        invoked_scope: "sparkle", attunement: "sparkle:x", match: {}
      )

      expect(lookout).not_to be_valid
      expect(lookout.errors[:attunement]).to be_present
    end
  end

  describe "what the person can see" do
    it "describes the condition in their words, normalizing a 'whenever' opener" do
      result = set!("item:action:added")

      expect(result[:human_when]).to eq("when something is added to the Claude list")
      expect(result[:attunement]).to eq("item:action:added")
      expect(set!("item:list:id:7", phrase: "whenever milk shows up")[:human_when]).to eq("when milk shows up")
    end

    it "refuses a custom lookout with no plain description" do
      expect { set!("item:action:added", phrase: "") }.to raise_error(/when_phrase/)
    end

    # The description says what they asked for; the attunement says what's really
    # being matched, which is the only thing that explains a surprising fire.
    it "puts the attunement underneath as a second line in the reminders list" do
      set!("item:action:added")

      row = Familiar::ReminderList.send(:rows_for, user).find { |r| r["record_type"] == "lookout" }
      expect(row["sublabel"]).to eq("when something is added to the Claude list\nitem:action:added")
    end

    it "carries the attunement into context so a near-duplicate is visible" do
      set!("item:action:added")

      lookout = Familiar::Context.send(:active_lookouts, convo).first
      expect(lookout[:attunement]).to eq("item:action:added")
    end
  end

  # Every custom lookout carries an empty match hash, so comparing those would
  # call any two lookouts on the same scope duplicates.
  describe "spotting a real duplicate" do
    let!(:shopping) {
      List.create!(name: "Shopping").tap { |l| UserList.create!(user: user, list: l, is_owner: true) }
    }

    it "doesn't flag a different attunement on the same scope" do
      set!("item:action:added item:list:name:/^Claude$/")

      confirm = talent[:confirm].call(
        {
          text:        "eggs",
          when:        "custom",
          attunement:  "item:action:added item:list:name:/^Shopping$/",
          when_phrase: "when something is added to Shopping",
        }, ctx
      )

      expect(confirm[:summary]).not_to match(/ALREADY waiting/)
    end

    it "does flag the same attunement twice" do
      set!("item:action:added")

      confirm = talent[:confirm].call(
        {
          text:        "again",
          when:        "custom",
          attunement:  "item:action:added",
          when_phrase: "when something is added",
        }, ctx
      )

      expect(confirm[:summary]).to match(/ALREADY waiting/)
    end
  end

  # A correction rewrites the attunement, so the twin check (string equality)
  # can't see it; a lookout set moments ago on the same scope is surfaced instead
  # so the correction can retire it.
  describe "a lookout set moments after another on the same scope" do
    def summary_for(attunement, text: "the other one")
      args = {
        text:        text,
        when:        "custom",
        attunement:  attunement,
        when_phrase: "when something is removed from the Claude list",
      }
      talent[:confirm].call(args, ctx)[:summary]
    end

    it "says what was just set, so a correction can retire it" do
      set!("item:action:added item:list:name:/^Claude$/", text: "milk landed")

      summary = summary_for("item:action:removed item:list:name:/^Claude$/")

      expect(summary).to include("JUST set", "milk landed", "cancel_reminder")
    end

    # The twin warning is the more specific of the two and says something this
    # one doesn't ("both will fire"), so an exact repeat must still get it.
    it "leaves an exact repeat to the twin warning" do
      set!("item:action:added", text: "milk landed")

      summary = summary_for("item:action:added")

      expect(summary).to match(/ALREADY waiting/)
      expect(summary).not_to include("JUST set")
    end

    # The window is the whole point: a lookout set last week is something they
    # decided on, not something they're in the middle of correcting.
    it "says nothing about a lookout that isn't recent" do
      set!("item:action:added item:list:name:/^Claude$/", text: "milk landed")
      Lookout.last.update!(created_at: 2.hours.ago)

      expect(summary_for("item:action:removed item:list:name:/^Claude$/")).not_to include("JUST set")
    end

    it "says nothing about one that's already been used up" do
      set!("item:action:added item:list:name:/^Claude$/", text: "milk landed")
      Lookout.last.update!(fired_at: Time.current)

      expect(summary_for("item:action:removed item:list:name:/^Claude$/")).not_to include("JUST set")
    end

    # A named condition carries no attunement, so there is nothing here to compare
    # and the twin check already covers it.
    it "stays out of the way of the named conditions" do
      set!("item:action:added item:list:name:/^Claude$/", text: "milk landed")

      summary = talent[:confirm].call({ text: "floss", when: "deploy" }, ctx)[:summary]

      expect(summary).not_to include("JUST set")
    end
  end

  # A named condition is resolved against real chores, places and calendars,
  # and then written as an ordinary attunement - matched by the same code.
  describe "the named conditions" do
    it "write an attunement like any other lookout" do
      confirm = talent[:confirm].call({ text: "floss", when: "deploy" }, ctx)

      expect(confirm[:resolved][:invoked_scope]).to eq("deploy")
      expect(confirm[:resolved][:attunement]).to eq("deploy")
    end
  end
end
