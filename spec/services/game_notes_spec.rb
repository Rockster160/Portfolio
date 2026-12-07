require "rails_helper"

RSpec.describe GameNotes do
  def render(text, players)
    described_class.render(text, players: players)
  end

  it "fills an inline ternary from the player count" do
    expect(render("Draw {{players > 2 ? 5 : 4}} cards", 3)).to eq("Draw 5 cards")
    expect(render("Draw {{players > 2 ? 5 : 4}} cards", 2)).to eq("Draw 4 cards")
  end

  it "chains ternaries, and takes words and quoted text as they are" do
    text = "{{ players >= 4 ? 6 : players == 3 ? \"five\" : a handful }}"

    expect([4, 3, 2].map { |count| render(text, count) }).to eq(["6", "five", "a handful"])
  end

  it "reads && and || as and and or" do
    text = "{{ players > 1 && players < 4 ? small : big }}"

    expect([2, 5].map { |count| render(text, count) }).to eq(["small", "big"])
  end

  it "keeps a colon or question mark inside quotes as text" do
    expect(render("{{ players > 2 ? \"Note: wait?\" : \"none\" }}", 3)).to eq("Note: wait?")
  end

  it "takes Liquid as written, blocks and filters too" do
    text = "{% if players == 2 %}Remove purple{% else %}Keep all{% endif %}, {{ players | times: 3 }} coins"

    expect(render(text, 2)).to eq("Remove purple, 6 coins")
    expect(render(text, 4)).to eq("Keep all, 12 coins")
  end

  it "leaves notes that won't render as they were written" do
    expect(render("Draw {% if players %} cards", 2)).to eq("Draw {% if players %} cards")
  end

  it "knows which notes change with the player count" do
    expect(described_class.dynamic?("Draw {{players > 2 ? 5 : 4}}")).to be(true)
    expect(described_class.dynamic?("{% if players == 2 %}x{% endif %}")).to be(true)
    expect(described_class.dynamic?("Deal the players 5 cards {{ other }}")).to be(false)
  end
end
