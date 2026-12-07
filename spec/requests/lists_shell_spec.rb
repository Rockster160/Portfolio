require "rails_helper"

# What the lists pages and the Lists app ask of the server to open lists from
# the device's own copy: changes by uuid, one sync for every copy held, the
# page without its layout, and the long-press menu.
RSpec.describe "Lists shell", type: :request do
  let(:user) { create(:user) }
  let(:list) { user.lists.create!(name: "Groceries") }

  before do
    allow(::Jil).to receive(:trigger)
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def post_json(path, body)
    post path, params: body.to_json, headers: {
      "CONTENT_TYPE" => "application/json",
      "ACCEPT"       => "application/json",
    }
    response.parsed_body
  end

  describe "changes" do
    it "answers each change by its uuid, and carries out a repeat once", :aggregate_failures do
      add = { uuid: SecureRandom.uuid, list_id: list.id, kind: "add", name: "Milk" }

      first = post_json("/lists/changes", { changes: [add] })
      second = post_json("/lists/changes", { changes: [add] })

      expect(first["results"]).to contain_exactly(
        hash_including("uuid" => add[:uuid], "status" => "applied"),
      )
      expect(second["results"]).to contain_exactly(hash_including("duplicate" => true))
      expect(list.list_items.where(name: "Milk").count).to eq(1)
    end
  end

  describe "sync" do
    it "sends the page of a held list that moved, and not one that didn't", :aggregate_failures do
      still = user.lists.create!(name: "Hardware")
      still.broadcast!
      list.broadcast!
      held_version = list.reload.version
      list.list_items.create!(name: "Bread")

      body = post_json("/lists/sync", {
        held: { list.id.to_s => held_version, still.id.to_s => still.reload.version },
      })

      expect(body["lists"].pluck("id")).to include(list.id, still.id)
      expect(body["pages"].keys).to eq([list.id.to_s])
      expect(body.dig("pages", list.id.to_s, "html")).to include(
        "Bread",
        "data-shell-path=\"/lists/#{list.id}\"",
      )
    end

    it "sends a list the device asked for but holds no copy of" do
      body = post_json("/lists/sync", { held: {}, want: [list.id] })

      expect(body["pages"].keys).to eq([list.id.to_s])
    end
  end

  describe "a page without its layout" do
    it "draws only the list, to swap in place", :aggregate_failures do
      get "/lists/#{list.id}", params: { shell: 1 }

      expect(response.body).to include("list-container", "data-list-id=\"#{list.id}\"")
      expect(response.body).not_to include("<html")
    end

    it "marks a plain list page as one the offline worker may keep" do
      get "/lists/#{list.id}"

      expect(response.body).to include('<meta name="lists-shell" content="ok">')
    end

    it "leaves a kiosk page out of it" do
      get "/lists/#{list.id}", params: { mode: :kiosk }

      expect(response.body).not_to include('name="lists-shell"')
    end
  end

  describe "the long-press menu" do
    it "keeps up to four lists in the order given", :aggregate_failures do
      lists = Array.new(5) { |index| user.lists.create!(name: "Menu #{index}") }
      device = AppDevice.issue!(user, name: "Phone", app: "lists").first
      allow_any_instance_of(AppDevice).to receive(:nudge!)

      patch "/lists/menu", params: { list_ids: lists.reverse.map(&:id) }.to_json, headers: {
        "CONTENT_TYPE" => "application/json",
        "ACCEPT"       => "application/json",
      }

      expect(response.parsed_body["menu"]).to eq(lists.reverse.first(4).map(&:id))
      expect(device).to be_persisted
    end
  end

  describe "a list's count" do
    it "turns off for this person only, and tells their Lists app", :aggregate_failures do
      other = create(:user)
      list.user_lists.create!(user: other)
      device = AppDevice.issue!(user, name: "Phone", app: "lists").first
      allow(AppDevicePushWorker).to receive(:perform_async)

      patch "/lists/counts", params: { list_id: list.id, show: false }.to_json, headers: {
        "CONTENT_TYPE" => "application/json",
        "ACCEPT"       => "application/json",
      }

      expect(response.parsed_body).to eq("list_id" => list.id, "show" => false)
      expect(user.user_lists.find_by(list: list).show_count).to be(false)
      expect(other.user_lists.find_by(list: list).show_count).to be(true)
      expect(AppDevicePushWorker).to have_received(:perform_async).with(device.id, { "settings" => true })
    end
  end
end
