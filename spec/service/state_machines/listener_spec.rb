RSpec.describe "State machine triggers under the listener syntax" do
  def hears?(listener, payload)
    Jil::ListenerMatch.call(listener, listener.split(":").first, payload)
  end

  let(:base) { { "sleep" => "napping", "loose" => true, "instance" => "Whisper", "class" => "Pet" } }

  it "tells entering from leaving" do
    off = base.merge("machine" => "sleep", "off" => "awake", "to" => "napping")
    expect(hears?("state-machine::Whisper off::awake", off)).to be(true)
    expect(hears?("state-machine::Whisper on::napping", off)).to be(false)
    expect(hears?("state-machine::Kennel off::awake", off)).to be(false)
  end

  it "filters on the rest of the instance, so a task needs no logic" do
    roaming = base.merge("check" => "roaming", "on" => "roaming")
    expect(hears?("state-machine::Whisper on::roaming loose::true", roaming)).to be(true)
    expect(hears?("state-machine::Whisper on::roaming loose::true", roaming.merge("loose" => false))).to be(false)
  end

  it "hears a timer by name, the class across instances, and changed" do
    expect(hears?("state-machine::Whisper timer::take_cover", base.merge("timer" => "take_cover"))).to be(true)
    expect(hears?("state-machine::Whisper timer::wake", base.merge("timer" => "take_cover"))).to be(false)
    expect(hears?("state-machine::Pet on::napping", base.merge("on" => "napping"))).to be(true)
    expect(hears?("state-machine::Whisper changed::true", base.merge("changed" => true))).to be(true)
    expect(hears?("state-machine::Whisper changed::true", base.merge("on" => "napping"))).to be(false)
  end

  it "hears the Foodies item coming off Whisper's list" do
    listener = "item:action::removed list:name::\"Whisper TODO\" name::\"Foodies! 🍖\""
    item = { "name" => "Foodies! 🍖", "action" => "removed", "list" => { "id" => 1, "name" => "Whisper TODO" } }
    expect(hears?(listener, item)).to be(true)
    expect(hears?(listener, item.merge("action" => "added"))).to be(false)
  end
end
