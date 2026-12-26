require "rails_helper"

RSpec.describe ModelFiles::Source do
  before { allow(Familiar::WebPage).to receive(:private_host?).and_return(false) }

  def zip(files)
    Zip::OutputStream.write_buffer { |out|
      files.each { |name, bytes|
        out.put_next_entry(name)
        out.write(bytes)
      }
    }.string
  end

  it "takes a link straight to a model" do
    stub_request(:get, "https://example.com/files/cable%20clip.stl").to_return(body: "solid")

    source = described_class.from_link("https://example.com/files/cable%20clip.stl")

    expect(source.names).to eq(["cable clip.stl"])
    expect(source.pick(nil).first.bytes).to eq("solid")
  end

  it "names the file by what the site calls it, after a redirect" do
    stub_request(:get, "https://example.com/dl/9").to_return(status: 302, headers: { "Location" => "/f" })
    stub_request(:get, "https://example.com/f").to_return(
      body: "x", headers: { "Content-Disposition" => 'attachment; filename="Hook.3mf"' },
    )

    expect(described_class.from_link("https://example.com/dl/9").names).to eq(["Hook.3mf"])
  end

  it "does not follow a redirect onto the house's network" do
    allow(Familiar::WebPage).to receive(:private_host?).with("192.168.0.2").and_return(true)
    stub_request(:get, "https://example.com/a.stl").to_return(
      status: 302, headers: { "Location" => "http://192.168.0.2/a.stl" },
    )

    expect { described_class.from_link("https://example.com/a.stl") }.to raise_error(/machine on the network/)
  end

  it "opens the file behind a GitHub page" do
    raw = stub_request(:get, "https://github.com/me/things/raw/main/clip.stl").to_return(body: "solid")

    described_class.from_link("https://github.com/me/things/blob/main/clip.stl")

    expect(raw).to have_been_requested
  end

  it "lists the models a page links to" do
    stub_request(:get, "https://example.com/thing").to_return(
      headers: { "Content-Type" => "text/html" },
      body:    '<a href="/f/lid.stl">Lid</a><a href="/f/base.stl">Base</a><a href="/about">About</a>',
    )

    expect(described_class.from_link("https://example.com/thing").names).to eq(["lid.stl", "base.stl"])
  end

  it "says when a person has to download it, without asking the site", :aggregate_failures do
    by_hand = ModelFiles::Download::ByHand

    expect { described_class.from_link("https://www.printables.com/model/3161-3d-benchy") }.to raise_error(by_hand) { |e|
      expect(e.site).to eq("Printables")
    }
    stub_request(:get, "https://shop.example.com/m").to_return(status: 403)
    expect { described_class.from_link("https://shop.example.com/m") }.to raise_error(by_hand)
  end

  describe "a zip" do
    let(:source) {
      described_class.from_file("set.zip", zip({
        "files/Box Lid.stl"        => "lid",
        "files/Box Base.stl"       => "base",
        "__MACOSX/files/._Lid.stl" => "junk",
        "README.txt"               => "hi",
      }))
    }

    it "holds each model in it and nothing else" do
      expect(source.names).to eq(["Box Lid.stl", "Box Base.stl"])
    end

    it "needs to be told which, unless there's one", :aggregate_failures do
      expect(source.pick(nil)).to eq([])
      expect(source.pick("lid").map(&:bytes)).to eq(["lid"])
      expect(source.pick("Box Base.stl, lid").map(&:bytes)).to eq(["base", "lid"])
      expect(source.pick("all").size).to eq(2)
      expect(source.pick("box")).to eq([])
      expect(source.pick("lid, handle")).to eq([])
    end

    it "says so when it won't open" do
      expect { described_class.from_file("set.zip", "nope") }.to raise_error("that zip wouldn't open")
    end
  end
end
