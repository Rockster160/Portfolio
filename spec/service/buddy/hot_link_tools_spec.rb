require "rails_helper"

# Hot links changed by talking to Buddy land in the same library the Hot links
# page edits, and every change unticks back off.
RSpec.describe "Buddy hot link tools" do
  let(:user) { create(:user) }
  let(:chat) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }
  let(:shower) {
    {
      "id"     => "shower-id",
      "title"  => "Shower",
      "icon"   => "drop.fill",
      "action" => { "kind" => "command", "value" => "log Shower" },
    }
  }
  let(:car) {
    {
      "id"     => "car-id",
      "title"  => "Car",
      "icon"   => "car.fill",
      "action" => { "kind" => "folder", "links" => [] },
    }
  }

  before {
    user.update!(hot_links: [shower, car])
    allow(AppDevicePushWorker).to receive(:perform_async)
  }

  def run(name, payload)
    tool = Buddy::Tools[name]
    normalized, errors = Buddy::Tools.validate_payload(tool, payload)
    raise errors.join(", ") if errors.any?

    ctx = Buddy::ToolContext.new(user, conversation: chat)
    resolved = normalized.merge(tool[:confirm].call(normalized, ctx)[:resolved])
    # The way a level-2 row reaches `execute`: through JSON and back.
    resolved = JSON.parse(resolved.to_json).symbolize_keys
    tool[:execute].call(resolved, Buddy::ToolContext.new(user, conversation: chat))
  end

  def undo(result)
    Buddy::Reverter.call(JSON.parse(result[:revert].to_json))
  end

  def titles
    user.reload.hot_links.pluck("title")
  end

  def link(title)
    user.reload.hot_links.find { |saved| saved["title"] == title }
  end

  describe "edit_hot_link" do
    it "adds one with a plain-word icon and a color name, on the watch, and undoes it" do
      result = run(:edit_hot_link, {
        title:   "Coffee",
        value:   "log coffee",
        icon:    "mug",
        color:   "red",
        show_on: "watch",
      })

      coffee = link("Coffee")
      expect(coffee["action"]).to eq("kind" => "command", "value" => "log coffee")
      expect(coffee.values_at("icon", "color")).to eq(["mug.fill", "#EF4444"])
      expect(AppDevices::HotLinkPlaces.call(user)[:watch].last).to eq(coffee["id"])

      undo(result)
      expect(titles).to eq(%w[Shower Car])
      expect(user.reload.hot_link_places).to eq({})
    end

    it "adds a new one that arrives naming itself, or naming nothing in quotes" do
      run(:edit_hot_link, { link: "Teeth", title: "Teeth", value: "log Teeth" })
      run(:edit_hot_link, { link: "\"\"", title: "Water", value: "log water" })

      expect(titles).to eq(%w[Shower Car Teeth Water])
    end

    it "renames one and keeps what it does" do
      run(:edit_hot_link, { link: "shower", title: "Rinse" })

      expect(titles).to eq(%w[Rinse Car])
      expect(link("Rinse")["action"]).to eq("kind" => "command", "value" => "log Shower")
    end

    it "removes one" do
      result = run(:edit_hot_link, { link: "Shower", remove: true })
      expect(titles).to eq(%w[Car])

      undo(result)
      expect(titles).to eq(%w[Shower Car])
    end

    it "runs a task saved by its id, found by its name" do
      task = Task.create!(
        user:     user,
        name:     "Garage Door",
        listener: "tell:garage",
        code:     "// noop",
        enabled:  true,
      )

      run(:edit_hot_link, { title: "Garage", kind: "task", value: "garage door" })

      expect(link("Garage")["action"]).to include("kind" => "task", "value" => task.id.to_s)
    end

    it "toggles an item on a list it finds by name" do
      list = user.lists.create!(name: "Before Bed")

      run(:edit_hot_link, {
        title: "Fae toys",
        kind:  "list_toggle",
        value: "before bed",
        item:  "Fae toys",
      })

      expect(link("Fae toys")["action"]).to include(
        "kind"  => "list_toggle",
        "value" => list.id.to_s,
        "data"  => { "item" => "Fae toys" },
      )
    end

    it "puts a new one in a folder" do
      run(:edit_hot_link, { title: "Start Car", value: "start car", in_folder: "car" })

      expect(link("Car").dig("action", "links")).to eq([link("Start Car")["id"]])
    end

    it "says what's missing instead of saving a link that can't run", :aggregate_failures do
      message = { title: "Hello", kind: "buddy" }
      odd_icon = { title: "Odd", value: "x", icon: "spaceship" }
      unknown = { link: "nothing like it", title: "X" }

      expect { run(:edit_hot_link, message) }.to raise_error(/needs a message/)
      expect { run(:edit_hot_link, odd_icon) }.to raise_error(/no icon/)
      expect { run(:edit_hot_link, unknown) }.to raise_error(/no hot link/)
      expect(titles).to eq(%w[Shower Car])
    end
  end

  describe "set_hot_link_places" do
    it "sets what the watch shows, in order, and undoes it" do
      user.update!(hot_link_places: { "watch" => ["car-id"] })

      result = run(:set_hot_link_places, { place: "watch", links: "Shower, Car" })
      expect(AppDevices::HotLinkPlaces.call(user.reload)[:watch]).to eq(%w[shower-id car-id])

      undo(result)
      expect(user.reload.hot_link_places).to eq("watch" => ["car-id"])
    end

    it "refuses what the place can't run" do
      site = {
        "id"     => "web",
        "title"  => "Site",
        "action" => { "kind" => "url", "value" => "https://example.com" },
      }
      user.update!(hot_links: [shower, site])

      on_watch = { place: "watch", links: "Site" }

      expect { run(:set_hot_link_places, on_watch) }.to raise_error(/can't run Site/)
    end
  end
end
