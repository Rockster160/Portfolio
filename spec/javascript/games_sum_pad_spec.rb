require "rails_helper"

# The points pad takes several numbers as one entry and shows all of them until
# they're added.
RSpec.describe "Games points pad" do
  def press(*pressed)
    JsRunner.eval_module(
      <<~JS,
        const amounts = await import(#{Rails.root.join("app/javascript/src/support/amounts.js").to_s.to_json});
        const text = #{pressed.map(&:to_s).to_json}.reduce((so_far, key) => amounts.pressAmountKey(so_far, key), "");
        const total = amounts.totalOf(amounts.parseAmounts(text));
        process.stdout.write(JSON.stringify({ shown: amounts.draftText(text), total, sum: amounts.sumText(43, total) }));
      JS
      symbolize: true,
    )
  end

  it "keeps every number on show and adds them up" do
    expect(press(5, :+, 1, 8, :-, 2)).to eq({ shown: "5 + 18 − 2", total: 21, sum: "43 + 21 = 64" })
  end

  it "takes a single number, or a negative one", :aggregate_failures do
    expect(press(1, 8)).to include(shown: "18", total: 18)
    expect(press(:-, 7)).to eq({ shown: "−7", total: -7, sum: "43 − 7 = 36" })
  end

  it "shows a sign waiting for its number, and changes it when the other is pressed", :aggregate_failures do
    expect(press(5, :+)).to include(shown: "5 +", total: 5)
    expect(press(5, :+, :-)).to include(shown: "5 −", total: 5)
    expect(press(:-, :+)).to include(shown: "", total: 0)
  end

  it "deletes one press at a time, and clears the lot", :aggregate_failures do
    expect(press(5, :+, 8, :back, :back)).to include(shown: "5", total: 5)
    expect(press(5, :+, 8, :clear)).to include(shown: "", total: 0)
  end

  it "drops a leading zero and stops at five digits in each number" do
    expect(press(0, 5, :+, 1, 2, 3, 4, 5, 6)).to include(shown: "5 + 12345")
  end
end
