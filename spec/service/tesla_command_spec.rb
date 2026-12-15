require "rails_helper"

RSpec.describe TeslaCommand do
  # Every command sent to the car says so, as a `say` rather than a `ping`: the
  # car acts silently, and a push would interrupt for something the person just
  # asked for or automation doing its job.
  describe "announcing" do
    # `Tesla` forwards everything to a TeslaControl via method_missing, so the
    # double stands in for the controller; a verified double of Tesla itself
    # implements none of these.
    let(:controller) { instance_double(TeslaControl) }
    let(:says) { [] }

    before do
      allow(TeslaControl).to receive(:me).and_return(controller)
      allow(controller).to receive_messages(
        vin:       "5YJ3E1EA9NF355991",
        start_car: true,
        off_car:   true,
        honk:      true,
        doors:     true,
        set_temp:  true,
      )
      allow(described_class).to receive(:broadcast)
      allow(::Notify).to receive(:say) { |msg, *| says << msg }
      allow(::Notify).to receive(:ping)
    end

    it "says one line for every command, parsed or not, and never pushes it" do
      described_class.command(:start)
      described_class.command(:off)
      described_class.command(:honk)
      described_class.command(:lock)
      described_class.command(:temp, "74")
      described_class.command(:pirouette)

      expect(says.length).to eq(6)
      expect(says.uniq.length).to eq(6)
      expect(says[4]).to include("74")
      expect(says[5]).to include("pirouette")
      expect(::Notify).not_to have_received(:ping)
    end

    # The quick path only parses and hands off to TeslaCommandWorker, which
    # dispatches for real; announcing in both places would say it twice.
    it "stays quiet on the quick pass and lets the worker do the talking" do
      allow(TeslaCommandWorker).to receive(:perform_async)

      described_class.quick_command(:start)

      expect(says).to be_empty
      expect(TeslaCommandWorker).to have_received(:perform_async).with("start", "")
    end
  end

  # The dashboard Tesla cell renders straight off the broadcast, so each flag
  # and the broadcast move together.
  describe ".proxy_unreachable!" do
    before do
      DataStorage.where(name: :tesla_proxy_unreachable).delete_all
      allow(described_class).to receive(:broadcast)
    end

    it "sets and clears the flag, pushing each change to the dashboard" do
      described_class.proxy_unreachable!(true)
      expect(DataStorage[:tesla_proxy_unreachable]).to be(true)

      described_class.proxy_unreachable!(false)
      expect(DataStorage[:tesla_proxy_unreachable]).to be(false)
      expect(described_class).to have_received(:broadcast).with({}).twice
    end

    # The clear path runs after every successful command, so a no-op has to
    # stay a no-op: no row churn and no redundant redraw.
    it "does nothing at all when the value is unchanged" do
      DataStorage[:tesla_proxy_unreachable] = false

      expect {
        described_class.proxy_unreachable!(false)
      }.not_to(change { DataStorage.find_by(name: :tesla_proxy_unreachable).updated_at })
      expect(described_class).not_to have_received(:broadcast)
    end

    # `loading: false` is what stops the dashboard spinner, so it goes out even
    # when the flag itself didn't move.
    it "still broadcasts an unchanged value when extra data rides along" do
      DataStorage[:tesla_proxy_unreachable] = true

      described_class.proxy_unreachable!(true, loading: false)

      expect(described_class).to have_received(:broadcast).with({ loading: false })
    end

    it "coerces truthy input so the stored flag is always a real boolean" do
      described_class.proxy_unreachable!("yes")

      expect(DataStorage[:tesla_proxy_unreachable]).to be(true)
    end
  end

  describe ".error!" do
    before do
      DataStorage.where(name: :tesla_error).delete_all
      allow(described_class).to receive(:broadcast)
    end

    it "holds the failure and pushes it to the dashboard" do
      described_class.error!("Wakeup Error: timed out", loading: false)

      expect(DataStorage[:tesla_error]).to eq("Wakeup Error: timed out")
      expect(described_class).to have_received(:broadcast).with({ loading: false })
    end

    it "clears it once a request gets through, and stays quiet when nothing had gone wrong" do
      DataStorage[:tesla_error] = "Wakeup Error: timed out"

      described_class.error!(nil)
      described_class.error!(nil)

      expect(DataStorage[:tesla_error]).to be_nil
      expect(described_class).to have_received(:broadcast).with({}).once
    end

    it "rides along on every broadcast the cell reads" do
      DataStorage[:tesla_error] = "Wakeup Error: timed out"
      allow(described_class).to receive(:broadcast).and_call_original
      allow_any_instance_of(TeslaControl).to receive(:cached_vehicle_data).and_return(
        { state: "online" },
      )

      expect(described_class.format_data[:error]).to eq("Wakeup Error: timed out")
    end
  end
end
