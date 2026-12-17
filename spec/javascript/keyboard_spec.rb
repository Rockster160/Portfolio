require "rails_helper"

# Desktop behavior (Enter sends, a click focuses) follows a physical keyboard,
# which the browser reports as a fine pointer.
RSpec.describe "Keyboard check (JS-side)" do
  let(:module_path) { Rails.root.join("app/javascript/src/support/keyboard.js").to_s }

  def keyboard?(fine:)
    JsRunner.eval_module(
      <<~JS,
        globalThis.window = { matchMedia: () => ({ matches: #{fine} }) };
        const { hasKeyboard } = await import(#{module_path.to_json});
        console.log(JSON.stringify(hasKeyboard()));
      JS
    )
  end

  it "goes by the pointer", :aggregate_failures do
    expect(keyboard?(fine: true)).to be(true)
    expect(keyboard?(fine: false)).to be(false)
  end
end
