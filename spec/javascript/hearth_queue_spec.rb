require "rails_helper"

# The Hearth's press queue: a press is written down before it's sent, keeps
# the moment it was made, never expires, and a refusal stays where it can be
# seen until someone dismisses it.
RSpec.describe "Hearth press queue" do
  let(:result) { JsRunner.output("spec/javascript/hearth_queue_runner.js") }

  it "keeps presses through an outage of any length and sends them after a reload",
    :aggregate_failures do
      expect(result["kept_while_offline"]).to eq(%w[spell complete])
      expect(result["sent_after_a_day"]).to eq(%w[spell complete])
      expect(result["left_after_landing"]).to eq(0)
    end

  it "stamps each request with when it was pressed and when it went out", :aggregate_failures do
    expect(result["stamped"]).to include("client_mutation_id", "client_pressed_at")
    expect(result["stamped"]["client_pressed_at"]).to include("boot_id" => "boot-1", "trusted" => false)
    expect(result["pressed_clock_unchanged"]).to be(true)
    expect(result["sent_clock"]).to include("boot_id" => "boot-1")
    expect(result["sent_clock"]["elapsed_ms"]).to be > 1000
  end

  it "keeps an id the caller already gave its request" do
    expect(result["caller_id_kept"]).to eq("given")
  end

  it "keeps a refused press, marked failed with the server's reason, without sending it again",
    :aggregate_failures do
      expect(result["after_refusal"]).to eq([
        { "kind" => "ritual", "failed" => true, "reason" => "That ritual is gone" },
      ])
      expect(result["entries_hide_failed"]).to eq(0)
      expect(result["failed_not_resent"]).to eq(0)
    end

  it "lets a failed press be dismissed", :aggregate_failures do
    expect(result["dismissed"]).to be(true)
    expect(result["after_dismiss"]).to eq(0)
  end
end
