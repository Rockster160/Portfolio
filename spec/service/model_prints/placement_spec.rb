require "rails_helper"

RSpec.describe ModelPrints::Placement do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :kumoko) }
  let(:base) { "http://hass.local:8123" }
  let(:bed) { "clear" }
  let(:sent) { [] }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(Dispel::Devices::Hass).to receive(:connection).and_return([base, {}])
    allow(Instance).to receive(:named).and_return(instance_double(Instance, form_of: bed))
    answers(:print_queue_add, { ok: true, item: { id: "a1b2c3" } })
  end

  def answers(script, response)
    stub_request(:post, "#{base}/api/services/script/#{script}?return_response").to_return { |request|
      sent << [script, JSON.parse(request.body, symbolize_names: true)]
      { body: { service_response: response }.to_json }
    }
  end

  def print(**attributes)
    @print ||= ModelPrint.create!(
      user:         user,
      conversation: conversation,
      name:         "clip",
      status:       :sliced,
      path:         "clip-1H26M.gcode",
      seconds:      5160,
      **attributes,
    )
  end

  def place(**)
    described_class.call(print(**))
    print.reload
  end

  def said
    conversation.messages.order(:id).last.body
  end

  it "queues it last, and says how long it is and when it prints", :aggregate_failures do
    place(copies: 2)

    expect(sent).to eq([
      [:print_queue_add, { file: "clip-1H26M.gcode", copies: 2, position: "bottom", source: user.username }],
    ])
    expect(print).to have_attributes(status: "done", queue_item: "a1b2c3", started_at: nil)
    expect(said).to eq("**clip** ×2 is in the queue (1h 26m). It prints once the bed is cleared.")
    expect(WebPushNotifications).to have_received(:send_to_familiar).with(hash_including(users: [user]))
  end

  it "starts it when asked for now and the bed is clear", :aggregate_failures do
    answers(:octoprint_print_path, { started: true })

    place(timing: :now, copies: 3, path: "my prints/clip.gcode")

    expect(sent.first).to eq([:octoprint_print_path, { path: "my%20prints/clip.gcode" }])
    expect(sent.last).to match([:print_queue_add, hash_including(copies: 2, position: "top")])
    expect(print.started_at).to be_present
    expect(said).to eq("**clip** is printing (1h 26m). 2 more in the queue.")
  end

  it "still says it's printing when the other copies can't be queued", :aggregate_failures do
    answers(:octoprint_print_path, { started: true })
    answers(:print_queue_add, { ok: false, reason: "The queue is full." })

    place(timing: :now, copies: 2)

    expect(print).to be_done
    expect(said).to include("is printing (1h 26m)", "The other 1 may not be in the queue: The queue is full.")
  end

  it "puts it next when the printer turns it down", :aggregate_failures do
    answers(:octoprint_print_path, { started: false, message: "The printer is printing; nothing was started." })

    place(timing: :now)

    expect(sent.last).to match([:print_queue_add, hash_including(position: "top")])
    expect(said).to include("next in the queue", "Not started, since it didn't start: The printer is printing")
  end

  context "with something still on the bed" do
    let(:bed) { "occupied" }

    it "never starts it", :aggregate_failures do
      place(timing: :now)

      expect(sent.map(&:first)).to eq([:print_queue_add])
      expect(said).to include("next in the queue", "the bed isn't marked clear")
    end
  end

  it "doesn't start one asked for long ago" do
    print(timing: :now).update!(created_at: 2.hours.ago)
    place

    expect(sent.map(&:first)).to eq([:print_queue_add])
  end

  it "doesn't queue it too when the printer never says whether it started", :aggregate_failures do
    stub_request(:post, /octoprint_print_path/).to_raise(RestClient::Exceptions::ReadTimeout)

    place(timing: :now)

    expect(sent).to eq([])
    expect(print).to be_failed
    expect(said).to include("Check it before sending it again")
  end

  it "says when Home Assistant can't be reached", :aggregate_failures do
    stub_request(:post, /print_queue_add/).to_raise(Errno::ECONNREFUSED)

    place

    expect(print).to be_failed
    expect(said).to include("on the printer as clip-1H26M.gcode")
  end

  it "only ever places it once" do
    place
    described_class.call(print)

    expect(sent.size).to eq(1)
  end
end
