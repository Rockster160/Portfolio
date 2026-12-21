require "rails_helper"

RSpec.describe "Summons page", type: :request do
  let(:user) { create(:user) }

  before { allow(::Arcana).to receive(:invoke).and_return(true) }

  it "draws each chip as its label, answering with the choice" do
    summons = user.summonses.create!(question: "Who did: Dishes?", options: [
      {
        "type"     => "chips",
        "question" => "Who did it?",
        "choices"  => ["Rockster160", "Alchemibluum"],
        "labels"   => { "Rockster160" => "Me", "Alchemibluum" => "Chelsea" },
      },
    ])

    sign_in(user)
    get summons_path(summons)

    chips = Nokogiri::HTML(response.body).css(".summons-chip")
    expect(chips.map { |chip| chip.at_css("span").text }).to eq(["Me", "Chelsea"])
    expect(chips.map { |chip| chip.at_css("input")["value"] }).to eq(["Rockster160", "Alchemibluum"])
  end
end
