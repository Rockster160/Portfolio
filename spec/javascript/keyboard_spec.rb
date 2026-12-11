require "rails_helper"

# Desktop behavior (Enter sends, a click focuses) follows a physical keyboard,
# which the Mac app's web view hides behind a phone's coarse pointer.
RSpec.describe "Keyboard check (JS-side)" do
  let(:module_path) { Rails.root.join("app/javascript/src/support/keyboard.js").to_s }

  def check(fine:, native: nil)
    JsRunner.eval_module(<<~JS, symbolize: true)
      globalThis.window = {
        matchMedia: () => ({ matches: #{fine} }),
        FamiliarNative: #{native.to_json},
      };
      const { hasKeyboard, inMacApp } = await import(#{module_path.to_json});
      console.log(JSON.stringify({ keyboard: hasKeyboard(), mac: inMacApp() }));
    JS
  end

  it "counts the Mac app as having one, whatever its pointer says" do
    expect(check(fine: false, native: { mac: true })).to eq(keyboard: true, mac: true)
  end

  it "goes by the pointer everywhere else", :aggregate_failures do
    expect(check(fine: true)).to eq(keyboard: true, mac: false)
    expect(check(fine: false, native: { mac: false })).to eq(keyboard: false, mac: false)
  end
end
