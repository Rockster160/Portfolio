require "rails_helper"

RSpec.describe "print_model talent" do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :kumoko) }
  let(:talent) { Familiar::Talents[:print_model] }

  before do
    allow(PrinterCommand).to receive(:owner).and_return(user)
    allow(Familiar::WebPage).to receive(:private_host?).and_return(false)
    allow(ModelPrintRelayWorker).to receive(:perform_async)
  end

  def run(payload={})
    ctx = Familiar::TalentContext.new(user, conversation: conversation)
    confirm = talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
  end

  def attach(name, bytes="solid")
    message = conversation.messages.create!(user: user, direction: :outbound, state: :sent, body: "")
    message.files.attach(ModelFiles.store(io: StringIO.new(bytes), name: name))
    message
  end

  it "sends the file they attached to be sliced, with only what they asked for", :aggregate_failures do
    attach("Cable Clip (v2).stl")

    result = run({ quality: :fine, copies: 2 })

    print = ModelPrint.last
    expect(result[:sent]).to eq(["Cable_Clip_v2"])
    expect(print).to have_attributes(copies: 2, timing: "queued", status: "waiting", conversation: conversation)
    expect(print.settings).to eq({ "quality" => "fine" })
    expect(print.file.download).to eq("solid")
    expect(ModelPrintRelayWorker).to have_received(:perform_async).with(print.id)
    expect(conversation.messages.last.metadata["talent_name"]).to eq("print_model")
  end

  it "asks which, and sends nothing, when there are several", :aggregate_failures do
    message = attach("lid.stl", "lid")
    message.files.attach(ModelFiles.store(io: StringIO.new("base"), name: "base.stl"))

    expect(run[:choose]).to contain_exactly("lid.stl", "base.stl")
    expect(ModelPrint.count).to eq(0)
    expect(run({ parts: "lid" })[:sent]).to eq(["lid"])
  end

  it "starts only the first of several, and queues the rest" do
    message = attach("lid.stl", "lid")
    message.files.attach(ModelFiles.store(io: StringIO.new("base"), name: "base.stl"))

    run({ parts: "all", when: :now })

    expect(ModelPrint.order(:id).map(&:timing)).to eq(["now", "queued"])
  end

  it "hands a site that needs a person back to them", :aggregate_failures do
    result = run({ url: "https://makerworld.com/en/models/40146" })

    expect(result).to include(site: "MakerWorld", download: "https://makerworld.com/en/models/40146")
    expect(ModelPrint.count).to eq(0)
  end

  it "says when there's nothing to print, or no printer", :aggregate_failures do
    expect { run }.to raise_error(/no model file in this thread/)
    allow(PrinterCommand).to receive(:owner).and_return(nil)
    expect { run }.to raise_error(/no 3D printer/)
  end

  it "shows the model file in the thread the companion reads" do
    message = attach("clip.stl")

    items = Familiar::Oracle::History.build(conversation, upto: message)

    expect(items.last).to eq({ role: :user, content: "[attached model file: clip.stl]" })
  end

  it "takes it back off the queue when the print is dispelled" do
    allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
    removal = stub_request(:post, "http://hass.local:8123/api/services/script/print_queue_remove?return_response")
    removal.with(body: { id: "a1b2c3" }.to_json).to_return(body: "{}")
    attach("clip.stl")
    run
    ModelPrint.last.tap { |print| print.update!(queue_item: "a1b2c3") }.destroy!

    expect(removal).to have_been_requested
  end
end
