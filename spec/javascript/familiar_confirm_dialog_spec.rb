require "rails_helper"

# The Familiar's own yes-or-no dialog, drawn as one of its modals instead of the
# page's confirm(), so it takes the theme and Text size like the rest.
RSpec.describe "Familiar confirm dialog" do
  let(:result) { JsRunner.output("spec/javascript/familiar_confirm_dialog_runner.js") }

  it "draws a Familiar modal with the question, Cancel and the action named" do
    danger = result["danger"]

    expect(danger["classes"]).to eq("familiar-modal familiar-confirm")
    expect(danger["open"]).to be(true)
    expect(danger["title"]).to be_nil
    expect(danger["message"]).to eq('Delete "Water plants"?')
    expect(danger["buttons"]).to eq([
      { "text" => "Cancel", "classes" => "familiar-modal-btn" },
      { "text" => "Delete", "classes" => "familiar-modal-btn familiar-modal-btn-danger" },
    ])
  end

  it "starts on Cancel when the action deletes something, and on the action otherwise" do
    expect(result["danger"]["focused"]).to eq("Cancel")
    expect(result["titled"]["focused"]).to eq("Run it")
  end

  it "answers yes from its action and takes itself off the page" do
    expect(result["danger"]["answer"]).to be(true)
    expect(result["danger"]["left_behind"]).to eq(0)
  end

  it "titles it when asked, and answers no from Cancel" do
    titled = result["titled"]

    expect(titled["title"]).to eq("Production script")
    expect(titled["buttons"].last["classes"]).to eq("familiar-modal-btn familiar-modal-btn-primary")
    expect(titled["answer"]).to be(false)
  end

  it "answers no from the backdrop, but not from a tap inside it" do
    expect(result["backdrop"]["open_after_inside_tap"]).to be(true)
    expect(result["backdrop"]["answer"]).to be(false)
  end

  it "answers no when Escape closes it" do
    expect(result["escape"]["answer"]).to be(false)
  end
end
