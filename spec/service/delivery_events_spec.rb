require "rails_helper"

# `delivery:action:created|updated|delivered|delayed|cancelled|declined`, so a spell can react
# to a package the way it reacts to a list item or a chore.
#
# AmazonOrder is a cache-backed PORO with no model callbacks, so this hangs off
# the one thing every writer goes through — AmazonOrder.save. That covers the
# email parsers, the dashboard channel and Familiar without any of them having to
# announce themselves.
RSpec.describe DeliveryEvents do
  let(:user) { User.me }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(ActionCable.server).to receive(:broadcast)
    allow(::Arcana).to receive(:invoke)
    MeCrystal.set(:amazon_deliveries, [])
    AmazonOrder.clear
  end

  def row(overrides={})
    {
      "order_id"        => "111-1",
      "item_id"         => "ASIN-1",
      "name"            => "Computer Desk",
      "delivery_date"   => "2026-08-06",
      "delivered"       => nil,
      "carrier"         => "amazon",
      "tracking_number" => nil,
      "amount"          => 20.4,
      "email_ids"       => [],
      "errors"          => [],
    }.merge(overrides)
  end

  def stock!(rows)
    MeCrystal.set(:amazon_deliveries, rows)
    AmazonOrder.clear
  end

  def fired
    calls = []
    allow(::Arcana).to receive(:invoke) { |_u, scope, data| calls << [scope, data] }
    yield
    calls
  end

  describe "what it announces" do
    it "fires created for a row that wasn't there before" do
      calls = fired {
        AmazonOrder.reload
        AmazonOrder.create(order_id: "111-1", item_id: "ASIN-1").tap { |o|
          o.name = "Computer Desk"
          o.delivery_date = Date.parse("2026-08-06")
        }
        AmazonOrder.save
      }

      expect(calls.length).to eq(1)
      scope, data = calls.first
      expect(scope).to eq(:delivery)
      expect(data).to include("action" => "created", "name" => "Computer Desk")
    end

    it "fires delivered when the flag flips" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.delivered = true
        AmazonOrder.save
      }

      expect(calls.map { |pair| pair.last["action"] }).to eq(["delivered"])
    end

    it "fires delayed when the date slips, and says what it was" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.delivery_date = Date.parse("2026-08-09")
        AmazonOrder.save
      }

      _scope, data = calls.first
      expect(data).to include("action" => "delayed", "delivery_date" => "2026-08-09", "previous_date" => "2026-08-06")
    end

    # Earlier is good news, not a slip.
    it "calls a date moving earlier an ordinary update" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.delivery_date = Date.parse("2026-08-04")
        AmazonOrder.save
      }

      expect(calls.map { |pair| pair.last["action"] }).to eq(["updated"])
    end

    it "fires updated for a rename" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.name = "Standing Desk"
        AmazonOrder.save
      }

      expect(calls.map { |pair| pair.last["action"] }).to eq(["updated"])
    end

    # Arrived AND moved is one event, and it's the one that matters.
    it "announces an arrival once, not twice" do
      stock!([row])

      calls = fired {
        order = AmazonOrder.reload.first
        order.delivered = true
        order.delivery_date = Date.parse("2026-08-09")
        AmazonOrder.save
      }

      expect(calls.map { |pair| pair.last["action"] }).to eq(["delivered"])
    end

    it "fires cancelled when the order is cancelled, and says what it was" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.status = :cancelled
        AmazonOrder.save
      }

      expect(calls.map(&:last)).to contain_exactly(include("action" => "cancelled", "status" => "cancelled"))
    end

    it "fires declined when the payment is declined" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.status = :declined
        AmazonOrder.save
      }

      expect(calls.map { |pair| pair.last["action"] }).to eq(["declined"])
    end

    # Clearing a declined payment is good news, and an ordinary update.
    it "calls a declined order clearing an update, carrying what it was" do
      stock!([row("status" => "declined")])

      calls = fired {
        AmazonOrder.reload.first.status = nil
        AmazonOrder.save
      }

      _scope, data = calls.first
      expect(data).to include("action" => "updated", "status" => "", "previous_status" => "declined")
    end

    it "carries the window and where it came from" do
      stock!([row])

      calls = fired {
        order = AmazonOrder.reload.first
        order.time_range = "2-6 PM"
        order.source = "Shopify"
        AmazonOrder.save
      }

      _scope, data = calls.first
      expect(data).to include("action" => "updated", "time_range" => "2-6 PM", "source" => "Shopify")
      expect(data).not_to have_key("previous_status")
    end
  end

  # What a spell's attunement line does with the payload, end to end.
  describe "an attunement on it" do
    def payload_for(&block)
      calls = fired(&block)
      calls.first.last
    end

    it "matches a cancellation and not a delivery" do
      stock!([row])
      cancelled = payload_for {
        AmazonOrder.reload.first.status = :cancelled
        AmazonOrder.save
      }

      expect(Arcana::AttunementMatch.call("delivery:action:cancelled", :delivery, cancelled)).to be_truthy
      expect(Arcana::AttunementMatch.call("delivery:action:delivered", :delivery, cancelled)).to be_falsey
    end

    it "matches on the name and carrier" do
      stock!([row])
      delivered = payload_for {
        AmazonOrder.reload.first.delivered = true
        AmazonOrder.save
      }

      expect(Arcana::AttunementMatch.call("delivery:action:delivered name:/desk/i", :delivery, delivered)).to be_truthy
      expect(Arcana::AttunementMatch.call("delivery:carrier::ups", :delivery, delivered)).to be_falsey
    end
  end

  describe "what it stays quiet about" do
    it "says nothing when a cancelled order is saved again" do
      stock!([row("status" => "cancelled")])

      calls = fired {
        AmazonOrder.reload
        AmazonOrder.save
      }

      expect(calls).to be_empty
    end

    it "says nothing when the save changed nothing" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload
        AmazonOrder.save
      }

      expect(calls).to be_empty
    end

    # Re-parsing an email appends an id. That is not news about the package,
    # and firing on it would make the invocation useless to attune to.
    it "says nothing when only the bookkeeping moved" do
      stock!([row])

      calls = fired {
        AmazonOrder.reload.first.email_ids = [1, 2, 3]
        AmazonOrder.save
      }

      expect(calls).to be_empty
    end

    it "says nothing about a row that went away" do
      stock!([row, row("item_id" => "ASIN-2", "name" => "Light Sockets")])

      calls = fired {
        AmazonOrder.reload.last.destroy
        AmazonOrder.save
      }

      expect(calls).to be_empty
    end
  end

  # An invocation that blows up must not take the write with it — the row is
  # already saved by the time this runs.
  it "keeps the save when the invocation raises" do
    stock!([row])
    allow(::Arcana).to receive(:invoke).and_raise("boom")

    AmazonOrder.reload.first.name = "Standing Desk"
    expect { AmazonOrder.save }.not_to raise_error
    expect(AmazonOrder.reload.first.name).to eq("Standing Desk")
  end

  it "is a scope an attunement is allowed to name" do
    expect(Arcana::AttunementMatch.known_scope?("delivery")).to be(true)
  end
end
