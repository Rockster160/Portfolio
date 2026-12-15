RSpec.describe Arcana::Runes::Monitor do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) {
    <<-ARCANA
      d27ea = Monitor.loading("hello", true)::Monitor
      ge7eb = Monitor.broadcast("hello", {
        b4424 = MonitorData.content(" 46m  47m  46m  3h\n\n[ico mdi-garage font-size: 100px; color: green;]\n\n\n")::MonitorData
        ie22c = MonitorData.timestamp("")::MonitorData
        id94e = MonitorData.blip(null)::MonitorData
        id94e = MonitorData.data()::MonitorData
      }, false)::Monitor
    ARCANA
  }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Monitor]
  #   #loading(String:UUID)
  #   #broadcast(String:UUID content(MonitorData))
  # *[MonitorData]
  #   #content(Text)
  #   #timestamp(Date|Boolean)
  #   #blip(Numeric?)
  #   #data(Hash)

  describe "#broadcast" do
    # Every broadcast carries who it belongs to, so a hearth can tell a feed meant
    # for its owner from one that merely shares a group name with a housemate's.
    it "stamps the broadcast with its owner" do
      allow(MonitorChannel).to receive(:broadcast_to)

      execute

      expect(MonitorChannel).to have_received(:broadcast_to).with(
        user,
        hash_including(owner_id: user.id),
      ).at_least(:once)
    end

    # A card that asked for its own view of a channel gets the answer to
    # itself; every other screen on the channel keeps what it was showing.
    context "when a card asked with a view" do
      let(:code) {
        <<~ARCANA
          a = Monitor.broadcast("turnips", {
            b = MonitorData.content("Week 49")::MonitorData
          }, false)::Monitor
          c = Monitor.broadcast("other", {
            d = MonitorData.content("Elsewhere")::MonitorData
          }, false)::Monitor
        ARCANA
      }
      let(:input_data) { { channel: "turnips", view: "card-1", refresh: true } }

      it "addresses the answer on that channel to the card, and nothing else" do
        sent = []
        allow(MonitorChannel).to receive(:broadcast_to) { |_user, data| sent << data }

        execute

        expect(sent.find { |data| data[:channel] == "turnips" }).to include(view: "card-1")
        expect(sent.find { |data| data[:channel] == "other" }).not_to have_key(:view)
      end

      it "keeps one card's view out of what a phone widget reads next" do
        allow(MonitorChannel).to receive(:broadcast_to)
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

        execute

        expect(Rails.cache.read(described_class.widget_key(user, "turnips"))).to be_nil
        expect(Rails.cache.read(described_class.widget_key(user, "other"))).to include(result: "Elsewhere")
      end
    end

    # A group nothing is tagged with exists for a hearth only because something
    # was sent to it, so the picker can offer it.
    it "remembers the groups it's aimed at as ones a hearth can watch" do
      allow(MonitorChannel).to receive(:broadcast_to)
      ::Arcana.cast(
        user,
        <<~ARCANA,
          h = Hash.new({
            c = Keyval.new("sound", "wake")::Keyval
            d = Keyval.new("groups", "Nursery")::Keyval
          })::Hash
          a = Monitor.broadcast("byte", {
            b = MonitorData.data(h)::MonitorData
          }, false)::Monitor
        ARCANA
      )

      expect(Familiar::HearthFeedGroups.names(user)).to include("Nursery")
    end
  end
end
