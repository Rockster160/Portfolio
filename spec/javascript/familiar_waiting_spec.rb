require "rails_helper"

# What the questions screen does with the server's list, and which messages
# send it back to ask again.
RSpec.describe "Familiar questions waiting (client)" do
  let(:result) {
    JsRunner.eval_module(<<~JS)
      import { carriesQuestion, reconcile, waitingLabel } from "./app/javascript/src/pages/familiar/waiting.js";

      import { olderThanLoaded } from "./app/javascript/src/pages/familiar/store.js";

      const sent = (id, hour) => ({ id, created_at: `2026-01-02T0${hour}:00:00Z` });
      const loaded = [sent(5, 5), sent(6, 6)];
      const item = (id) => ({ message: { id } });
      const synced = reconcile([1, 2], [item(2), item(3)]);
      console.log(JSON.stringify({
        added:   synced.added.map((i) => i.message.id),
        settled: synced.settled,
        waiting: synced.waiting,
        older:   [olderThanLoaded(loaded, sent(1, 1)), olderThanLoaded(loaded, sent(5, 1)), olderThanLoaded(loaded, sent(9, 9)), olderThanLoaded([], sent(1, 1))],
        labels:  [waitingLabel(1), waitingLabel(4)],
        carries: [
          { metadata: { action_request_id: "abc" } },
          { metadata: { kind: "production_script" } },
          { metadata: { kind: "familiar" } },
          {},
        ].map(carriesQuestion),
      }));
    JS
  }

  it "adds what's new and settles what's gone, leaving the rest where it is", :aggregate_failures do
    expect(result["added"]).to eq([3])
    expect(result["settled"]).to eq(["1"])
    expect(result["waiting"]).to eq(["2"])
  end

  it "asks again only for a message with a card on it" do
    expect(result["carries"]).to eq([true, true, false, false])
  end

  # An old card repainted by its answer isn't a new message at the top of a
  # thread that starts days after it.
  it "tells an old message from a new one or one already loaded" do
    expect(result["older"]).to eq([true, false, false, false])
  end

  it "counts in words for the button's label" do
    expect(result["labels"]).to eq(["1 question waiting", "4 questions waiting"])
  end
end
