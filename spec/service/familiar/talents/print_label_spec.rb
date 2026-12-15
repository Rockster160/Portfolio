require "rails_helper"

RSpec.describe "print_label talent" do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }
  let(:talent) { Familiar::Talents[:print_label] }

  before { allow(WebPushNotifications).to receive(:send_to_familiar) }

  def ctx
    Familiar::TalentContext.new(user, conversation: conversation)
  end

  def run(payload)
    confirm = talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
  end

  def card
    user.messages.order(:id).last
  end

  it "posts a card for a box with the title and address its QR button gives", :aggregate_failures do
    box = create(:box, user: user, name: "Camping Tote")

    result = run({ kind: :box, name: "camping tote" })

    expect(result).to include(title: "Camping Tote", url: "https://rdjn.me/b/#{box.param_key}")
    expect(LabelPrinter::Card.card?(card)).to be(true)
    expect(card.metadata["label"]).to include(
      "title" => "Camping Tote",
      "url"   => "rdjn.me/b/#{box.param_key}",
    )
    expect(card.as_wire[:label_print]).to include(
      printed: 0,
      closed:  false,
      url:     "rdjn.me/b/#{box.param_key}",
      href:    "https://rdjn.me/b/#{box.param_key}",
    )
    expect(card.as_wire[:label_print][:preview]).to start_with("data:image/png;base64,")
  end

  it "takes the box filed most recently when none is named" do
    create(:box, user: user, name: "Old Bin")
    create(:box, user: user, name: "New Bin")

    expect(run({ kind: :box })[:title]).to eq("New Bin")
  end

  it "finds a game by part of its name, and casts a spell only when asked", :aggregate_failures do
    game = GameTemplate.create!(user: user, name: "Tea Dragon Society")
    spell = create(:spell, user: user, name: "Garage Door")

    expect(run({ kind: :game, name: "tea dragon" })[:url]).to eq("https://#{game.short_url}")
    expect(run({ kind: :spell, name: "garage door" })[:url]).to eq("https://#{spell.short_url}")
    casting = run({ kind: :spell, name: "garage door", casts: true })
    expect(casting[:url]).to eq("https://#{spell.touchstone_url}")
  end

  it "prints a title of their own over the name" do
    create(:box, user: user, name: "Bin 4")

    result = run({ kind: :box, name: "bin 4", title: "Camping Gear" })

    expect(result[:title]).to eq("Camping Gear")
  end

  it "says why when there's nothing to make a label for" do
    expect { run({ kind: :game, name: "Nonexistent" }) }.to raise_error(/no game called/)
  end

  it "replaces the open card for the same box, and leaves other boxes'", :aggregate_failures do
    create(:box, user: user, name: "Bin 4")
    create(:box, user: user, name: "Bin 5")
    run({ kind: :box, name: "bin 4" })
    first = card
    run({ kind: :box, name: "bin 5" })
    other = card
    run({ kind: :box, name: "bin 4", title: "Camping Gear" })

    expect(first.reload.metadata["superseded"]).to be(true)
    expect(other.reload.metadata["superseded"]).to be_nil
  end
end
