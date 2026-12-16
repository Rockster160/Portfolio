require "rails_helper"

# The hands of the background lore pass.
#
# It used to answer once with a JSON blob that Rails applied, which is why it
# could only ever ADD: forty truncated labels was not enough to judge overlap,
# there was no way to look further, and nothing could fix a row already wrong.
# Every tangle found in prod on 19 Aug was something it had written and then had
# no means to repair.
RSpec.describe Familiar::Compile::Toolbox do
  let(:user) { create(:user) }
  let(:messages) { [say("The fence gate is sticking and the latch is bent.")] }
  let(:box)      { described_class.new(user: user, conversation: convo, messages: messages) }
  let(:other) { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

  def say(body, direction: :outbound, at: Time.current, meta: {})
    convo.messages.create!(
      user: user, direction: direction, state: :delivered, body: body, metadata: meta, created_at: at,
    )
  end

  describe "writing" do
    it "holds something new and reports the id back" do
      answer = box.call("write_lore", { "kind" => "concept", "content" => "Their gate latch is bent.", "tags" => ["home"] })

      lore = Lore.where(user: user).last
      expect(answer).to eq("held as ##{lore.id}")
      expect(lore.tag_list).to eq(["home"])
      expect(box.written).to eq([lore])
    end

    # Provenance the old path had and the tool must not lose: the stamp used to
    # be "last thing they said", which pointed both of Suki's lore at a
    # goodnight message containing neither subject.
    it "points the row at the message its content actually came from" do
      box.call("write_lore", { "kind" => "concept", "content" => "Their fence gate is sticking and the latch is bent." })

      expect(Lore.where(user: user).last.source_message).to eq(messages.first)
    end

    it "leaves provenance empty rather than pointing somewhere wrong" do
      box.call("write_lore", { "kind" => "concept", "content" => "Their dentist moved to November." })

      expect(Lore.where(user: user).last.source_message).to be_nil
    end

    it "refuses a near-duplicate and says to revise instead" do
      user.lore.create!(kind: :concept, content: "Their gate latch is bent.", severity: 0)

      answer = box.call("write_lore", { "kind" => "concept", "content" => "their gate latch is bent" })

      expect(Lore.where(user: user).count).to eq(1)
    end

    it "clamps a severity outside the scale rather than failing the write" do
      box.call("write_lore", { "kind" => "concept", "content" => "Something enormous.", "severity" => 900 })

      expect(Lore.where(user: user).last.severity).to eq(100)
    end
  end

  describe "arming a check-in" do
    # Asking about something interrupts them, so trivia is refused however
    # plainly it was asked for.
    it "refuses one on something below the floor" do
      box.call("write_lore", { "kind" => "concept", "content" => "They prefer a big mug.", "severity" => 5, "check_in_days" => 3 })

      expect(Lore.where(user: user).last.check_in_at).to be_nil
    end

    it "never lands before the thing it is about is live" do
      box.call("write_lore", {
        "kind"          => "concept",
        "content"       => "Their mother has surgery next week.",
        "severity"      => 80,
        "relevant_days" => 7,
        "check_in_days" => 1,
      })

      lore = Lore.where(user: user).last
      expect(lore.relevant_at).to be_within(1.day).of(7.days.from_now)
      expect(lore.check_in_at).to be >= lore.relevant_at
    end

    # Rocco, 8 Sep: "when I told Familiar I'd be losing my job, the check-in was
    # scheduled months away. It's usually best to check in on somebody sooner
    # rather than later." `lore` 61, severity 86, "out of a job before
    # the end of the year" — read as a date the answer is December, read as a
    # person it is tomorrow.
    describe "how long something heavy may be left" do
      it "will not leave one of the big ones sitting for months" do
        box.call("write_lore", {
          "kind"          => "followup",
          "content"       => "Rocco was told he will be out of a job before the end of the year.",
          "severity"      => 86,
          "check_in_days" => 96,
        })

        lore = Lore.where(user: user).last
        expect(lore.check_in_at).to be < 3.days.from_now
      end

      it "leaves a middling one a week and a light one a month" do
        box.call("write_lore", { "kind" => "followup", "content" => "The deck project stalled.", "severity" => 60, "check_in_days" => 90 })
        box.call("write_lore", { "kind" => "followup", "content" => "They are learning to bake bread.", "severity" => 30, "check_in_days" => 90 })

        middling, light = Lore.where(user: user).order(:id).last(2)
        expect(middling.check_in_at).to be_between(6.days.from_now, 9.days.from_now)
        expect(light.check_in_at).to be_between(29.days.from_now, 32.days.from_now)
      end

      # The bound is on the freehand distance, never on the date. A dated thing
      # keeps its slot on the far side of the thing it is about — which is the
      # whole reason the prompt insists a future date goes in `relevant_days`.
      it "still holds a heavy dated one until the thing has happened" do
        box.call("write_lore", {
          "kind"          => "followup",
          "content"       => "Their mother has surgery on Wed 30 Sep 2026.",
          "severity"      => 90,
          "relevant_days" => 22,
          "check_in_days" => 23,
        })

        lore = Lore.where(user: user).last
        expect(lore.check_in_at).to be >= lore.relevant_at
        expect(lore.check_in_at).to be > 21.days.from_now
      end

      it "asks sooner than it was told to, never later" do
        box.call("write_lore", { "kind" => "followup", "content" => "A bereavement in the family.", "severity" => 95, "check_in_days" => 0 })

        expect(Lore.where(user: user).last.check_in_at).to be < 2.days.from_now
      end
    end

    # New information can make a waiting one urgent, and the tool has to be able
    # to say so in both directions.
    describe "moving one that is already waiting" do
      let!(:lore) {
        user.lore.create!(
          kind: :followup, content: "Out of a job before the end of the year.",
          severity: 86, check_in_at: 96.days.from_now,
        )
      }

      it "pulls it in when the news got closer" do
        box.call("set_check_in", { "id" => lore.id, "days" => 1, "note" => "The last day is now 11 Sep." })

        expect(lore.reload.check_in_at).to be < 3.days.from_now
        expect(lore.notes.pluck(:body)).to eq(["The last day is now 11 Sep."])
      end

      # Without this the horizon would have nowhere to yield to: `days` is
      # bounded for anything heavy, so "her surgery moved to October" had no
      # field left that could hold the distance.
      it "can push one past an event that moved" do
        box.call("set_check_in", { "id" => lore.id, "relevant_days" => 40, "days" => 1 })

        lore.reload
        expect(lore.relevant_at).to be_within(1.day).of(40.days.from_now)
        expect(lore.check_in_at).to be >= lore.relevant_at
      end
    end

    describe "a dated follow-up given no check-in of its own" do
      def write(severity, relevant_days: 2)
        box.call("write_lore", {
          "kind"          => "followup",
          "content"       => "Interview with Brightwheel on Thursday.",
          "severity"      => severity,
          "relevant_days" => relevant_days,
        })
        Lore.where(user: user).last
      end

      it "is asked about in the days after its date" do
        lore = write(20)

        expect(lore.check_in_at).to be > lore.relevant_at.in_time_zone(user.timezone).end_of_day
        expect(lore.check_in_at).to be < lore.relevant_at + 4.days
      end

      it "isn't when it's a reminder kept only for its moment" do
        expect(write(10).check_in_at).to be_nil
      end

      it "isn't when its date has already been" do
        expect(write(20, relevant_days: 0).check_in_at).to be_nil
      end

      it "stays unasked once a later pass decides not to ask" do
        lore = write(20)

        box.call("set_check_in", { "id" => lore.id })

        expect(lore.reload.check_in_at).to be_nil
      end
    end

    it "clears one when no days are given" do
      lore = user.lore.create!(kind: :followup, content: "Their cat is in hospital.", severity: 70, check_in_at: 2.days.from_now)

      box.call("set_check_in", { "id" => lore.id })

      expect(lore.reload.check_in_at).to be_nil
    end

    # Prod, 6 Sep 2:29:19 PM. A note describing Eve's plants and yard work landed
    # on `lore` 42, "Check spray cans for blue" - a thought from 5
    # August about spray paint. 42's `check_in_at` is still null, so nothing else
    # about that call happened at all; the note was written first and
    # unconditionally, while `arm` is a no-op whenever `days` is blank. Note 88
    # had put the Whisper Quiet conversation onto lore 46 the same way on 4
    # Sep. `read_idea` hands the paragraph back to whoever opens the thread next.
    describe "the note it leaves" do
      let!(:lore) {
        user.lore.create!(kind: :concept, content: "Check spray cans for blue", severity: 60)
      }

      it "writes nothing when the call armed nothing" do
        expect {
          box.call("set_check_in", { "id" => lore.id, "note" => "Now includes the plants and yard work." })
        }.not_to change { LoreNote.count }
      end

      it "writes one when the call actually arms it" do
        box.call("set_check_in", { "id" => lore.id, "days" => 3, "note" => "Waiting on the paint order." })

        expect(lore.reload.notes.pluck(:body)).to eq(["Waiting on the paint order."])
      end

      it "writes one when the call clears an armed row" do
        lore.update!(kind: :followup, check_in_at: 2.days.from_now)

        box.call("set_check_in", { "id" => lore.id, "note" => "They sorted it themselves." })

        expect(lore.reload.notes.pluck(:body)).to eq(["They sorted it themselves."])
      end
    end
  end

  describe "tidying" do
    let!(:held) {
      user.lore.create!(kind: :concept, content: "After that, clear out the pantry.", severity: 10)
    }

    it "rewrites a row in place" do
      answer = box.call("revise_lore", { "id" => held.id, "content" => "Once the bedroom is sorted, clear out the pantry." })

      expect(answer).to eq("##{held.id} rewritten")
      expect(held.reload.content).to eq("Once the bedroom is sorted, clear out the pantry.")
    end

    # A cheap model editing what somebody said about themselves. The row is what
    # everything reads, so a bad rewrite is invisible without this.
    it "keeps the wording it replaced on the thread" do
      box.call("revise_lore", { "id" => held.id, "content" => "Something quite different." })

      expect(held.reload.notes.map(&:body).join).to include("After that, clear out the pantry.")
    end

    it "says so and changes nothing when the rewrite matches what is there" do
      answer = box.call("revise_lore", { "id" => held.id, "content" => held.content })

      expect(answer).to eq("unchanged")
      expect(held.reload.notes).to be_empty
    end

    it "retires one that stopped being worth holding" do
      box.call("close_lore", { "id" => held.id, "status" => "dropped", "note" => "Duplicate of the other." })

      expect(held.reload).to be_status_dropped
      expect(held.notes.map(&:body)).to include("Duplicate of the other.")
    end
  end

  # Lore 95 went `dropped` at 12:54 with nothing in the thread about it, no
  # receipt chip and no conversation_actions row - 34 minutes after the person asked to
  # ADD to it. The pile is theirs; `finish_idea` / `drop_idea` are how it gets
  # closed, in front of them, with a card they can dispel.
  describe "a row on their stash pile" do
    let!(:stashed) {
      user.lore.create!(kind: :stash, status: :active, content: "Alexa fan and blind commands")
    }

    it "cannot be dropped or closed as done" do
      box.call("close_lore", { "id" => stashed.id, "status" => "dropped" })
      box.call("close_lore", { "id" => stashed.id, "status" => "done" })

      expect(stashed.reload).to be_status_active
    end

    # What should have happened to 95: the Arcana/daytime note the person asked for
    # 34 minutes earlier appended to it, and the row left standing.
    it "can still be rewritten in place" do
      box.call("revise_lore", { "id" => stashed.id, "content" => "Alexa fan and blind commands, plus Arcana daytime" })

      expect(stashed.reload).to have_attributes(status: "active", content: /Arcana daytime/)
    end

    it "is not something this pass can add to" do
      box.call("write_lore", { "kind" => "stash", "content" => "Rocco needs a feature request for Inventory access" })

      expect(user.lore.kind_stash.count).to eq(1)
    end

    it "leaves an ordinary lore closable" do
      other_row = user.lore.create!(kind: :concept, content: "Something finished and done with.")

      box.call("close_lore", { "id" => other_row.id, "status" => "done" })

      expect(other_row.reload).to be_status_done
    end
  end

  # Every tool reaches rows through the same guard, so one person's pass can
  # never touch another's record however an id arrives.
  describe "somebody else's lore" do
    let!(:theirs) { other.lore.create!(kind: :followup, content: "Their own private thing.", severity: 60) }

    it "is not reachable by any of them" do
      %w[revise_lore close_lore set_check_in].each do |tool|
        answer = box.call(tool, { "id" => theirs.id, "content" => "x", "status" => "dropped", "days" => 1 })
        expect(answer).to match(/no lore/), "#{tool} reached across users"
      end

      expect(theirs.reload).to be_status_active
      expect(theirs.content).to eq("Their own private thing.")
    end
  end

  describe "looking things up" do
    it "searches past the rows it was shown" do
      user.lore.create!(kind: :concept, content: "Their cat is called Fae.", severity: 5)

      expect(box.call("search_lore", { "query" => "cat" })).to match(/Their cat is called Fae/)
    end

    it "says so plainly when nothing matches" do
      expect(box.call("search_lore", { "query" => "nothing like this" })).to eq("nothing held matching that")
    end

    # The stretch is already in front of the model; handing it back doubles the
    # prompt for nothing. Without ids it can only ever be called once — there is
    # nothing to pass as `before`.
    it "reads further back without repeating the stretch, with ids and times to page by" do
      old = say("We talked about the greenhouse last week.", at: 2.days.ago)

      answer = box.call("read_conversation", {})

      expect(answer).to include(old.body)
      expect(answer).not_to include(messages.first.body)
      expect(answer).to match(/^##{old.id} \[\w{3} \d+ \w{3}, \d+:\d\d[ap]m\] Them:/)
      expect(answer).to include("call again with before: #{old.id}")
    end

    it "pages further back when asked" do
      oldest = say("The very first thing.", at: 5.days.ago)
      middle = say("Something in between.", at: 2.days.ago)

      answer = box.call("read_conversation", { "before" => middle.id })

      expect(answer).to include(oldest.body)
      expect(answer).not_to include(middle.body)
    end

    it "says plainly when there is nothing older left" do
      first = say("The very first thing.", at: 5.days.ago)

      expect(box.call("read_conversation", { "before" => first.id })).to match(/start of the thread/)
    end

    it "keeps chips and hidden seeds out of what it reads back" do
      say("chip", direction: :inbound, at: 2.days.ago, meta: { "kind" => "familiar_activity" })

      expect(box.call("read_conversation", {})).not_to include("chip")
    end
  end

  it "answers rather than raising when a tool fails" do
    expect(box.call("write_lore", { "kind" => "concept", "content" => "x" * 10_000 })).to be_a(String)
  end

  it "says so for a tool that doesn't exist" do
    expect(box.call("wander_off", {})).to eq("no such tool")
  end
end
