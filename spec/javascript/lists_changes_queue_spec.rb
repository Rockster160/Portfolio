require "rails_helper"

# Changes on a lists page are kept on the device until the server answers for
# each one by its uuid, and handed to the Lists app on every write so the app
# can send them once it's closed.
RSpec.describe "Lists change queue" do
  let(:result) { JsRunner.output("spec/javascript/lists_changes_queue_runner.js") }

  it "keeps a change before anything is sent" do
    expect(result["kept_before_any_send"]).to eq(["check"])
    expect(result["tick_has_uuid_and_time"]).to be(true)
  end

  it "hands the app its copy on the first write" do
    expect(result["app_copy_after_first_write"]).to eq(["00000000-0000-4000-8000-000000000001"])
  end

  it "keeps everything with no signal" do
    expect(result["offline_keeps"]).to eq(["check", "add"])
  end

  it "keeps everything on a server error" do
    expect(result["server_error_keeps"]).to eq(["check", "add", "edit"])
  end

  it "sends one edit for a name retyped while waiting" do
    expect(result["edits_waiting"]).to eq(["Eggs (dozen)"])
  end

  it "sends oldest first and empties once answered, in the app's copy too" do
    expect(result["sent_in_order"]).to be(true)
    expect(result["after_answer"]).to eq([])
    expect(result["app_copy_after_answer"]).to eq(0)
    expect(result["answered_event"]).to be(true)
  end

  it "drops a change the server answered as missing" do
    expect(result["missing_dropped"]).to eq([])
  end

  it "moves the old per-list queue across with uuids" do
    expect(result["migrated"]).to eq([["add", "Bread"], ["uncheck", "3"], ["edit", "4"]])
    expect(result["legacy_key_left"]).to be(false)
    expect(result["migrated_have_uuids"]).to be(true)
  end
end
