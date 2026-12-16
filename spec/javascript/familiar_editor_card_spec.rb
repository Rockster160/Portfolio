require "rails_helper"

# The editor a shell thread opens in place of nano: the file in a box, and Save
# or Cancel sent back to the command waiting on it.
RSpec.describe "Familiar editor card (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/familiar_editor_card_runner.js") }

  it "opens with the file's text in a box, and Cancel and Save under it" do
    expect(result["opened"]).to eq({
      "box"     => "Fixed the thing\n",
      "buttons" => ["Cancel", "Save"],
    })
  end

  # A history refetch repaints every message, and coming back to the app does
  # one. A half-edited file must survive it.
  it "keeps what was typed through a repaint" do
    expect(result["after_repaint"]).to eq("Fixed the thing\nAnd another\n")
  end

  it "sends the edited text on Save and nothing on Cancel" do
    expect(result["sent"]).to eq([
      { "requestId" => "a", "value" => "Fixed the thing\nAnd another\n" },
      { "requestId" => "b", "value" => nil },
    ])
  end

  it "settles into a line saying what happened to the file, with no box" do
    expect(result["settled"]["saved"]).to include("✓ Saved")
    expect(result["settled"]["cancelled"]).to include("Cancelled, the file was left as it was")
    expect(result["settled"]["box_after"]).to be_nil
  end
end
