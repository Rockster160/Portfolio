require "rails_helper"

# The words around a row on a checklist card: the chip above it naming what a
# tap acts on, and the one line under it.
RSpec.describe "Checklist rows" do
  let(:result) { JsRunner.output("spec/javascript/checklist_rows_runner.js") }

  describe "the chip above a row" do
    let(:label) { result["label"] }

    it "labels by talent and agenda kind, defaulting to an event, and nothing for an unknown talent" do
      expect(label.except(*label.keys.grep(/override/))).to eq(
        "add_task"       => "New Agenda Task",
        "edit_task"      => "Edit Agenda Task",
        "add_event"      => "New Agenda Event",
        "add_invocation" => "New Agenda Invocation",
        "add_no_kind"    => "New Agenda Event",
        "log_event"      => "New Logged Event",
        "remove_item"    => "Remove List Item",
        "unknown"        => nil,
      )
    end

    # A card whose rows are all the same talent turns the chip off with `null`.
    it "lets a row override the chip, including turning it off entirely" do
      expect(label.values_at("override_off", "override_replaced", "override_unknown")).to eq(
        [nil, "Before Bed", "Bedtime"],
      )
    end
  end

  # A ticked box beside "Remove oat milk" reads two ways at once, and once the
  # row has run, UNticking is what puts the thing back. Removal rows say which
  # it is in words.
  describe "the hint under a removal row" do
    # Each talent keeps its own verb in both.
    it "says the tick removes while pending, and that unticking puts it back once run" do
      expect(result["pending"].values).to all(be_present)
      expect(result["pending"].values).to all(satisfy { |hint| hint.exclude?("untick") })
      expect(result["pending"]["unlink_records"]).to eq("Tap to unlink them")
      expect(result["executed_dispellable"].values).to all(include("untick"))
      expect(result["executed_dispellable"]["unlink_records"]).to eq(
        "Unlinked — untick to link them again",
      )
    end

    # A caption under every additive row is noise that stops being read, and a
    # row that ran and can't be reversed has its box locked: promising an
    # untick there is worse than saying nothing. Finished rows have their
    # strike-through and glyph.
    it "says nothing for additive, unknown, locked or finished rows, or with no options" do
      silent = result["silent"]

      expect(silent.keys).to match_array(
        %w[log_event complete_chore add_list_item create_chore unknown_talent no_talent] +
          %w[executed_locked dispelled failed expired superseded working no_options],
      )
      expect(silent.values).to all(be_nil)
    end

    # A before-bed card is every row the same talent, and "Tap to remove it"
    # describes the mechanism rather than what the person is doing.
    it "uses a row's own words in place of the talent's, even for a talent with none" do
      expect(result["override"]).to include(
        "pending"  => "Tap when it's done",
        "executed" => "Done - untick to put it back",
        "additive" => "Tap when it's done",
      )
    end

    # The override says the words, never when they apply.
    it "does not let a row's own words change which rows get a line" do
      expect(result["override"].values_at("locked", "dispelled")).to eq([nil, nil])
    end
  end

  # One slot per row for what its tick did, rather than a message of its own
  # under the card for every box.
  describe "what fills the slot under a row" do
    let(:note) { result["note"] }

    it "prefers the words saying what the tick means over the talent's report" do
      expect(note["hint_beats_receipt"]).to eq("Done - untick to put it back")
    end

    # The row's own label is just "Shower"; which list it went to is only in
    # the receipt.
    it "gives the receipt the slot where nothing else claims it" do
      expect(note["receipt_when_no_hint"]).to eq("Added Shower to Rockster160 ✓")
    end

    it "keeps the dispel's own words on the row" do
      expect(note["dispelled"]).to eq("Dispelled - unmarked Dishes")
    end

    # Pending has nothing to report, a quiet talent leaves it to the ✓, and a
    # failed row has its error inline already.
    it "says nothing before a tap, for a quiet talent, on a failure, or for a row carrying nothing" do
      expect(note.values_at("pending_says_nothing", "quiet_talent", "failed", "empty", "nothing")).to all(be_nil)
    end
  end

  # A job-mail row links the email it is about, so whether it really is a
  # rejection can be decided by reading it, before the tap and after.
  describe "the mail behind a job-mail row" do
    let(:mail) { result["mail"] }

    it "links the mail before the tap, and still once it has run" do
      expect(mail["pending"]).to include("](https://ardesian.com/emails/51803)")
      expect(mail["executed"]).to include("](https://ardesian.com/emails/51803)", "untick to take the note back")
    end

    it "stays silent for the same talent with no hint of its own" do
      expect(mail["without_override"]).to be_nil
    end

    # These rows aren't removals; they borrow the slot because it's the only one
    # that renders markdown, and their receipt is the only thing that can link
    # the board row it just wrote.
    it "shares the slot with the receipt, so both links are reachable" do
      expect(mail["note"]).to include("](https://ardesian.com/interviews/88)", "](https://ardesian.com/emails/51803)")
    end
  end
end
