require "rails_helper"

# Picking who goes first on a game's setup screen keeps everyone where they sit
# and starts the turn order partway round. These drive the real module in node.
RSpec.describe "the games first player (JS-side)" do
  let(:cases) { JsRunner.output("spec/javascript/games_first_player_runner.js", symbolize: true)[:cases] }

  it "numbers each seat by its place in the turn order from whoever goes first" do
    expect(cases[:numbers_from_third]).to eq([3, 4, 1, 2])
    expect(cases[:numbers_from_first]).to eq([1, 2, 3])
  end

  it "hops between seats, slowing, and stops on the one picked" do
    expect(cases[:hops]).to eq(count: 14, last: 3, repeats: 0, in_range: true, slowing: true)
  end

  it "still visibly moves with two players, and stays put with one" do
    expect(cases[:two_players]).to eq(last: 0, repeats: 0)
    expect(cases[:one_player]).to eq([{ index: 0, delay: 0 }])
  end

  it "can pick any seat" do
    expect(cases[:random_seats]).to eq([0, 1, 2, 3, 4])
  end
end
