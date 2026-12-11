require "rails_helper"

RSpec.describe Arcana::Casting do
  # A spell that refreshes the same monitor view several times — the shape of a nap
  # press, which makes and releases a run of vows and each one recomputes the
  # Upcoming agenda — should recompute that view ONCE, at the end of the chain,
  # rather than once per refresh.
  describe "monitor refresh coalescing" do
    let(:user) { User.me }

    # Count the real dispatches (run_invocation is the inner method the coalescing
    # wrapper defers), and stand in for the monitor dispatch so no live monitor
    # spell actually runs. Other scopes are still invoked for real.
    def count_monitor_dispatch
      calls = []
      allow(described_class).to(
        receive(:run_invocation).and_wrap_original { |orig, usr, scope, data, **kw|
          next (calls << scope) && [] if scope.to_s == "monitor"

          orig.call(usr, scope, data, **kw)
        },
      )
      yield
      calls.length
    end

    it "fires one dispatch per distinct coalesced channel" do
      code = <<~ARCANA
        a = Monitor.refresh("upcoming", "")::Monitor
        b = Monitor.refresh("agenda", "")::Monitor
        c = Monitor.refresh("upcoming", "")::Monitor
      ARCANA
      expect(count_monitor_dispatch { described_class.call(user, code) }).to eq(2)
    end

    it "broadcasts a live status feed immediately instead of coalescing it" do
      # whisper-durations is exempt: each refresh dispatches inline (3), while the
      # repeated Upcoming recompute still collapses to one — 4 in total.
      code = <<~ARCANA
        a = Monitor.refresh("whisper-durations", "")::Monitor
        b = Monitor.refresh("upcoming", "")::Monitor
        c = Monitor.refresh("whisper-durations", "")::Monitor
        d = Monitor.refresh("upcoming", "")::Monitor
        e = Monitor.refresh("whisper-durations", "")::Monitor
      ARCANA
      expect(count_monitor_dispatch { described_class.call(user, code) }).to eq(4)
    end

    it "still dispatches when a refresh happens outside any cast" do
      # No coalescing unit active here, so it runs inline immediately.
      allow(described_class).to receive(:run_invocation).and_return([])
      expect(Arcana::RefreshCoalescer.active?).to be(false)
      described_class.invoke(user, :monitor, { channel: "upcoming" })
      expect(described_class).to have_received(:run_invocation).once
    end
  end
end
