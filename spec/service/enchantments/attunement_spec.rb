RSpec.describe "Enchantment invocations under the attunement syntax" do
  def hears?(attunement, payload)
    Arcana::AttunementMatch.call(attunement, attunement.split(":").first, payload)
  end

  let(:base) { { "sleep" => "napping", "loose" => true, "instance" => "Whisper", "archetype" => "Pet" } }

  it "tells entering from leaving" do
    off = base.merge("enchantment" => "sleep", "off" => "awake", "to" => "napping")
    expect(hears?("enchantment::Whisper off::awake", off)).to be(true)
    expect(hears?("enchantment::Whisper on::napping", off)).to be(false)
    expect(hears?("enchantment::Kennel off::awake", off)).to be(false)
  end

  it "filters on the rest of the instance, so a spell needs no logic" do
    roaming = base.merge("sign" => "roaming", "on" => "roaming")
    expect(hears?("enchantment::Whisper on::roaming loose::true", roaming)).to be(true)
    expect(hears?("enchantment::Whisper on::roaming loose::true", roaming.merge("loose" => false))).to be(false)
  end

  it "hears a timer by name, the archetype across instances, and changed" do
    expect(hears?("enchantment::Whisper timer::take_cover", base.merge("timer" => "take_cover"))).to be(true)
    expect(hears?("enchantment::Whisper timer::wake", base.merge("timer" => "take_cover"))).to be(false)
    expect(hears?("enchantment::Pet on::napping", base.merge("on" => "napping"))).to be(true)
    expect(hears?("enchantment::Whisper changed::true", base.merge("changed" => true))).to be(true)
    expect(hears?("enchantment::Whisper changed::true", base.merge("on" => "napping"))).to be(false)
  end

  it "hears the Foodies item coming off Whisper's list" do
    attunement = "item:action::removed list:name::\"Whisper TODO\" name::\"Foodies! 🍖\""
    item = { "name" => "Foodies! 🍖", "action" => "removed", "list" => { "id" => 1, "name" => "Whisper TODO" } }
    expect(hears?(attunement, item)).to be(true)
    expect(hears?(attunement, item.merge("action" => "added"))).to be(false)
  end
end
