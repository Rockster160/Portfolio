require "rails_helper"

RSpec.describe "Markdown hotkey toggle" do
  let(:pressed) { JsRunner.output("spec/javascript/markdown_toggle_runner.js") }

  it "wraps the selection and keeps the words selected" do
    expect(pressed["bold_word"]).to eq("a *«word»* here")
    expect(pressed["italic_word"]).to eq("a _«word»_ here")
    expect(pressed["code_word"]).to eq("run `«ls»` now")
  end

  it "takes the markers off on a second press, selected inside or around them" do
    expect(pressed["bold_again_inside"]).to eq("a «word» here")
    expect(pressed["bold_again_whole"]).to eq("a «word» here")
  end

  it "leaves whitespace around the selection outside the markers" do
    expect(pressed["trailing_space_outside"]).to eq("*«word»* next")
  end

  it "puts an empty pair at the caret, and takes it back off" do
    expect(pressed["caret_inserts_pair"]).to eq("a *|* b")
    expect(pressed["caret_in_empty_pair"]).to eq("a | b")
  end

  it "keeps a list or heading marker at the start of a line outside the markers" do
    expect(pressed["list_marker_outside"]).to eq("- *«item»*")
    expect(pressed["star_list_marker_outside"]).to eq("* *«item»*")
    expect(pressed["heading_marker_outside"]).to eq("## _«Title»_")
    expect(pressed["mid_line_dash_kept"]).to eq("x *«- y»*")
  end

  it "wraps each line of a multi-line selection, skipping blank ones" do
    expect(pressed["lines_each_wrapped"]).to eq("«*one*\n- *two*\n\n*three*»")
  end

  it "unwraps lines only when every one is wrapped" do
    expect(pressed["lines_all_wrapped_unwrap"]).to eq("«one\n- two»")
    expect(pressed["lines_some_wrapped_wrap_rest"]).to eq("«*one*\n*two*»")
  end

  it "does nothing to a selection of only whitespace" do
    expect(pressed["only_space_selected"]).to be_nil
  end
end
