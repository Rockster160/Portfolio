require "rails_helper"

RSpec.describe ModelPrints::Placement do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :kumoko) }
  let(:base) { "http://hass.local:8123" }
  let(:bed) { "clear" }
  let(:line) { { ok: true, items: [{ id: "f0f0f0" }], current: nil, paused: false } }
  let(:sent) { [] }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(Dispel::Devices::Hass).to receive(:connection).and_return([base, {}])
    allow(Instance).to receive(:named).and_return(instance_double(Instance, form_of: bed))
    answers(:print_queue_add, { ok: true, item: { id: "a1b2c3" } })
    answers(:print_queue_list, line)
    answers(:octoprint_print_path, { started: true })
  end

  def answers(script, response)
    stub_request(:post, "#{base}/api/services/script/#{script}?return_response").to_return { |request|
      sent << [script, JSON.parse(request.body, symbolize_names: true)]
      { body: { service_response: response }.to_json }
    }
  end

  # What was changed, leaving out the look at the queue.
  def changes
    sent.reject { |script, _| script == :print_queue_list }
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

  it "queues it last behind the others, and says how long it is and when it prints", :aggregate_failures do
    place(copies: 2)

    expect(changes).to eq([
      [:print_queue_add, { file: "clip-1H26M.gcode", copies: 2, position: "bottom", source: user.username }],
    ])
    expect(print).to have_attributes(status: "done", queue_item: "a1b2c3", started_at: nil)
    expect(said).to eq("**clip** ×2 is in the queue (1h 26m). It prints once the bed is cleared.")
    expect(WebPushNotifications).to have_received(:send_to_familiar).with(hash_including(users: [user]))
  end

  context "with nothing in line" do
    let(:line) { { ok: true, items: [], current: nil, paused: false } }

    it "starts it without being asked to", :aggregate_failures do
      place

      expect(changes).to eq([[:octoprint_print_path, { path: "clip-1H26M.gcode" }]])
      expect(print.started_at).to be_present
      expect(said).to eq("**clip** is printing (1h 26m).")
    end

    it "queues it when something is already printing", :aggregate_failures do
      answers(:octoprint_print_path, { started: false, reason: "busy", message: "The printer is printing." })

      place

      expect(changes.last).to match([:print_queue_add, hash_including(position: "bottom")])
      expect(print.started_at).to be_nil
      expect(said).to eq("**clip** is in the queue (1h 26m). It prints once the bed is cleared.")
    end

    it "queues a second one that arrives as the first is starting", :aggregate_failures do
      first = print.dup.tap { |other| other.update!(name: "lid") }
      described_class.call(first)
      place

      expect(changes.map(&:first)).to eq([:octoprint_print_path, :print_queue_add])
      expect(print).to have_attributes(status: "done", started_at: nil)
    end

    it "queues it when the line can't be checked" do
      stub_request(:post, /print_queue_list/).to_raise(RestClient::Exceptions::ReadTimeout)

      place

      expect(changes.map(&:first)).to eq([:print_queue_add])
    end

    context "when the bed isn't marked clear" do
      let(:bed) { "occupied" }

      it "queues it and says why", :aggregate_failures do
        place

        expect(changes.map(&:first)).to eq([:print_queue_add])
        expect(said).to include("the bed isn't marked clear")
      end
    end

    context "when the queue is paused" do
      let(:line) { { ok: true, items: [], current: nil, paused: true } }

      it "leaves it in the queue" do
        place

        expect(changes.map(&:first)).to eq([:print_queue_add])
      end
    end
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

      expect(changes.map(&:first)).to eq([:print_queue_add])
      expect(said).to include("next in the queue", "the bed isn't marked clear")
    end
  end

  it "doesn't start one asked for long ago" do
    print(timing: :now).update!(created_at: 2.hours.ago)
    place

    expect(changes.map(&:first)).to eq([:print_queue_add])
  end

  it "doesn't queue it too when the printer never says whether it started", :aggregate_failures do
    stub_request(:post, /octoprint_print_path/).to_raise(RestClient::Exceptions::ReadTimeout)

    place(timing: :now)

    expect(changes).to eq([])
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

    expect(changes.size).to eq(1)
  end
end
