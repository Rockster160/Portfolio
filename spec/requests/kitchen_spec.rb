require "rails_helper"

# The kitchen wall tablet: quick timers off the "kitchen" timer page, the
# recipes tagged for the kitchen, whose Familiar a timer can go to, and the
# page's own settings.
RSpec.describe "Kitchen tablet", type: :request do
  let(:user) { User.me }

  # On the Familiar host with the hearths, so the same worker keeps it offline.
  def sign_in(account=user)
    host! "familiar.example.com"
    super
  end

  def board
    JSON.parse(response.body[%r{<script type="application/json" id="kitchen-bootstrap">(.*?)</script>}m, 1])
  end

  describe "GET /kitchen" do
    before { sign_in }

    it "renders a page the offline worker will keep, with what it shows serialized in" do
      get "/kitchen"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('<meta name="familiar-shell" content="ok">')
      expect(response.body).to include('<meta name="familiar-version"')
      expect(board.keys).to include("quick_timers", "recipes", "members", "settings", "saved_at")
    end

    it "makes the kitchen timer page once, with named timers to start from" do
      2.times { get "/kitchen" }

      expect(user.timer_pages.where(slug: "kitchen").count).to eq(1)
      expect(board["quick_timers"]).to include(
        a_hash_including("name" => "Nuggets", "temperature" => "400°", "seconds" => 720),
      )
      expect(board["settings"]).to include("soft_off_minutes" => 30, "lights" => [])
    end

    it "uses a kitchen timer page the person already has" do
      page = user.timer_pages.create!(name: "Kitchen", slug: "kitchen", meta: { quicks_seeded: true })
      page.quick_buttons.create!(user: user, label: "Pizza: 425°", duration_seconds: 900)

      get "/kitchen"

      expect(board["quick_timers"]).to eq([
        {
          "id"          => page.quick_buttons.first.id,
          "name"        => "Pizza",
          "temperature" => "425°",
          "seconds"     => 900,
          "color"       => nil,
        },
      ])
    end

    it "offers only the recipes tagged for the kitchen, browsed by their other tags" do
      create_recipe("Deep Dish", tags: ["Kitchen", "Pizza"], timers: "Bake: 425° 25m")
      create_recipe("Toast", tags: ["breakfast"])
      create_recipe("Someone else's", tags: ["kitchen"], owner: create(:user))

      get "/kitchen"

      expect(board["recipes"].pluck("title")).to eq(["Deep Dish"])
      expect(board["recipes"].first).to include(
        "tags"   => ["Pizza"],
        "timers" => [{ "name" => "Bake", "seconds" => 1500, "temperature" => "425°" }],
      )
    end

    it "lists the household, the signed-in person first" do
      household_id = ChoreHouseholdMembership.find_by(user_id: user.id)&.chore_household_id ||
        create(:chore_household, owner_user: user).id
      partner = create(:user, username: "chelsea")
      user.update!(chore_household_id: household_id)
      partner.update!(chore_household_id: household_id)

      get "/kitchen"

      expect(board["members"].pluck("id")).to eq([user.id, partner.id])
    end
  end

  it "shows nothing to someone signed out" do
    host! "familiar.example.com"
    get "/kitchen"

    expect(response).to have_http_status(:redirect)
    expect(response.body).not_to include("kitchen-bootstrap")
  end

  describe "PATCH /kitchen/settings" do
    before {
      sign_in
      get "/kitchen"
    }

    def settings!(**params)
      patch "/kitchen/settings", params: params, as: :json
      response.parsed_body
    end

    it "saves a soft-off choice from the list and ignores one that isn't" do
      expect(settings!(soft_off_minutes: 0)["soft_off_minutes"]).to eq(0)
      expect(settings!(soft_off_minutes: 7)["soft_off_minutes"]).to eq(0)
    end

    it "keeps only light-like entity ids" do
      saved = settings!(lights: ["light.kitchen_main", "switch.under_cabinet", "lock.front", "nonsense"])

      expect(saved["lights"]).to eq(["light.kitchen_main", "switch.under_cabinet"])
    end
  end

  describe "GET /kitchen/hass_entities" do
    before { sign_in }

    it "offers the lights Home Assistant has, by name" do
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      states = [
        { entity_id: "light.kitchen", attributes: { friendly_name: "Kitchen" } },
        { entity_id: "sensor.oven", attributes: { friendly_name: "Oven" } },
      ]
      allow(RestClient::Request).to receive(:execute).and_return(instance_double(RestClient::Response, body: states.to_json))

      get "/kitchen/hass_entities"

      expect(response.parsed_body["entities"]).to eq([{ "entity_id" => "light.kitchen", "name" => "Kitchen" }])
    end

    it "offers nothing when Home Assistant can't be reached" do
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      allow(RestClient::Request).to receive(:execute).and_raise(Errno::ECONNREFUSED)

      get "/kitchen/hass_entities"

      expect(response.parsed_body["entities"]).to eq([])
    end
  end

  def create_recipe(title, tags:, timers: nil, owner: user)
    Recipe.create!(user: owner, title: title, tags: tags, timers: timers, public: false)
  end

  describe "a recipe sent from a phone" do
    let(:recipe) { Recipe.create!(user: user, title: "One-off Curry", ingredients: "Rice") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      sign_in
      get "/kitchen"
    end

    it "is handed to the page until the page says it has it" do
      sent = KitchenSend.send!(user: user, recipe: recipe)

      get "/kitchen"
      expect(board["sent"].pluck("key")).to eq([sent[:key]])
      expect(board["sent"].first["recipe"]).to include("title" => "One-off Curry")

      post "/kitchen/sent/#{sent[:key]}/taken"
      expect(response).to have_http_status(:no_content)

      get "/kitchen"
      expect(board["sent"]).to be_empty
    end
  end

  describe "POST /recipes/:id/send_to_kitchen" do
    let(:recipe) { Recipe.create!(user: user, title: "One-off Curry") }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    it "sends it to the kitchen and says so on the recipe" do
      sign_in
      get "/kitchen"

      post "/recipes/#{recipe.id}/send_to_kitchen"

      expect(response).to redirect_to(recipe_path(recipe))
      expect(flash[:notice]).to eq("Sent to the kitchen.")
      expect(KitchenSend.pending(user.timer_pages.find_by(slug: "kitchen")).size).to eq(1)
    end

    it "is offered on the recipe page only once there's a kitchen tablet" do
      sign_in
      get recipe_path(recipe)
      expect(response.body).not_to include("Send to kitchen")

      get "/kitchen"
      get recipe_path(recipe)
      expect(response.body).to include("Send to kitchen")
    end

    it "says why when there's no kitchen tablet" do
      sign_in

      post "/recipes/#{recipe.id}/send_to_kitchen"

      expect(flash[:alert]).to include("no kitchen tablet")
    end
  end
end
