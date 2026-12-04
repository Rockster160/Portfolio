RSpec.describe Jil::Methods::ListBuilder do
  let(:user) { create(:user) }
  let(:list) { create(:list, name: "Shopping") }
  let!(:drinks) {
    ListBuilder.create!(
      user:  user,
      list:  list,
      name:  "Drinks",
      items: [{ name: "Sprite Zero", stock: 3 }, { name: "Sunkist Zero", stock: 0, low: 20 }],
    )
  }

  def run(line)
    code = "out = #{line}::Numeric"
    Jil::Validator.validate!(code)
    Jil::Executor.call(user, code).ctx.dig(:vars, :out, :value)
  end

  it "reads an item's stock, any case" do
    expect(run('ListBuilder.stock("drinks", "sprite zero")')).to eq(3)
  end

  it "takes one off and says what's left" do
    expect(run('ListBuilder.adjust("Drinks", "Sprite Zero", -1)')).to eq(2)
    expect(drinks.reload.item_named("Sprite Zero")[:stock]).to eq(2)
  end

  it "never goes below nothing" do
    expect(run('ListBuilder.adjust("Drinks", "Sunkist Zero", -1)')).to eq(0)
    expect(drinks.reload.item_named("Sunkist Zero")).to include(stock: 0, low: 20)
  end

  it "sets a stock outright" do
    expect(run('ListBuilder.set_stock("Drinks", "Sunkist Zero", 24)')).to eq(24)
    expect(drinks.reload.item_named("Sunkist Zero")[:stock]).to eq(24)
  end

  it "tells an open page" do
    allow(ActionCable.server).to receive(:broadcast)

    run('ListBuilder.adjust("Drinks", "Sprite Zero", -1)')

    expect(ActionCable.server).to have_received(:broadcast).with("builder_#{drinks.id}_channel", hash_including(:builder_items))
  end

  it "is -1 for an item or a builder that isn't there" do
    expect(run('ListBuilder.adjust("Drinks", "Root Beer", -1)')).to eq(-1)
    expect(run('ListBuilder.stock("Pantry", "Sprite Zero")')).to eq(-1)
  end

  it "only reaches their own builders" do
    other = create(:user)
    ListBuilder.create!(user: other, list: list, name: "Mine", items: [{ name: "Milk", stock: 2 }])

    expect(run('ListBuilder.stock("Mine", "Milk")')).to eq(-1)
  end
end
