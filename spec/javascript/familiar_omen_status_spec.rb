require "rails_helper"

# The line under an omen bubble. Open versus resolved is carried by the tint
# and the bar down the side, so this writes only what the bubble cannot show on
# its own — and nothing at all when there is nothing to add.
RSpec.describe "Familiar omen status line" do
  let(:result) { JsRunner.output("spec/javascript/familiar_omen_status_runner.js") }

  # A fixed string under every open omen is a line that appears every single
  # time the feature is used and never once says anything the reader didn't
  # already have from the colour. The colour reading as an ERROR was a colour
  # problem, and was fixed as one.
  it "says nothing under a condition seen once" do
    expect(result["open_once"]).to eq("state" => "open", "text" => "")
    expect(result["open_no_count"]).to eq("state" => "open", "text" => "")
  end

  # One bubble carries the condition across every occurrence, so without this
  # the second and third times it happened would be invisible.
  it "counts the recurrences and names when it was last seen" do
    expect(result["open_repeated"]["text"]).to eq("Seen 3× · last 5:04 PM")
  end

  # The bubble's own timestamp is when the thing was first NOTICED. The two are
  # often days apart, so the clearing time is not something it already says.
  it "names when it cleared" do
    expect(result["resolved"]).to eq("state" => "resolved", "text" => "Resolved 5:04 PM")
  end

  # Nobody checked the condition - the person said stop asking. Calling that
  # "resolved" would be a record of something that never happened.
  it "never calls a dismissal a resolution" do
    expect(result["dismissed"]["text"]).to eq("Let go 5:04 PM")
    expect(result["dismissed"]["text"]).not_to match(/resolv/i)
    # It still RECEDES like a resolution - it is done being asked about.
    expect(result["dismissed"]["state"]).to eq("resolved")
  end

  it "drops the clock rather than the sentence when there's no time to show" do
    expect(result["open_repeated_no_clock"]["text"]).to eq("Seen 3×")
    expect(result["resolved_no_clock"]["text"]).to eq("Resolved")
  end

  it "has no opinion about a message that isn't an omen" do
    expect(result["missing"]).to be_nil
    expect(result["not_an_alert"]).to be_nil
  end

  # It comes off jsonb, and jsonb has handed over a string before now.
  it "reads a count that arrived as text" do
    expect(result["count_as_string"]["text"]).to eq("Seen 4×")
  end

  # An omen keeps ONE bubble for as long as it is open, which is what stops a
  # standing condition turning into a run of identical notifications - and is
  # also its one weakness: a thread moves on, and a bubble raised on Tuesday is
  # a hundred messages up by Thursday. The strip is pinned so an outstanding
  # thing cannot be lost by being scrolled past.
  describe "the pinned strip" do
    let(:row) { result["row"] }

    it "carries the caller's own sentence" do
      expect(row["once"]).to eq("The gate is open")
      expect(row["no_count"]).to eq("The gate is open")
    end

    it "reports the recurrences where there are any" do
      expect(row["repeated"]).to eq("The gate is open (×4)")
    end

    it "answers with something for a row carrying nothing" do
      expect(row["blank"]).to eq("")
      expect(row["nothing"]).to eq("")
    end

    # A job omen links the application it stands for, because the point of
    # having it in Familiar is getting to the timeline from it. The BUBBLE is where
    # that link works; a row is a label, and printing the address in it spends
    # the whole width on something nothing can be done with.
    it "prints a link's words and not its address" do
      expect(row["linked"]).to eq("Send availability: Reserv")
      expect(row["linked_counted"]).to eq("Take-home to do: Acme (×2)")
      expect(row["two_links"]).to eq("one then two")
    end

    it "leaves brackets that are not a link alone" do
      expect(row["not_a_link"]).to eq("The gate [north] is open")
    end

    # Scrolling a strip pinned over the pet put a full-height native scrollbar
    # down his side — worse than the problem, and over a list nobody wants to
    # scroll. Two are drawn and the rest are a count.
    describe "when several are outstanding at once" do
      let(:overflow) { result["overflow"] }

      it "draws at most two and counts the rest" do
        expect(overflow["max_rows"]).to eq(2)
        expect(overflow["one_over"]).to eq("+1 more outstanding")
        expect(overflow["many"]).to eq("+7 more outstanding")
      end

      it "says nothing while they all fit" do
        expect(overflow["zero"]).to be_nil
        expect(overflow["none"]).to be_nil
        expect(overflow["exactly_full"]).to be_nil
      end
    end
  end
end
