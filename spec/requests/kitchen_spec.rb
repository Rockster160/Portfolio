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
      expect(board.keys).to include("quick_timers", "recipes", "members", "buttons", "settings", "saved_at")
    end

    it "makes the kitchen timer page once, with named timers to start from" do
      2.times { get "/kitchen" }

      expect(user.timer_pages.where(slug: "kitchen").count).to eq(1)
      expect(board["quick_timers"]).to include(
        a_hash_including("name" => "Nuggets", "temperature" => "400°", "seconds" => 720),
      )
      expect(board["settings"]).to include("soft_off_minutes" => 30)
      expect(board["buttons"]).to eq([])
    end

    it "uses a kitchen timer page the person already has" do
      page = user.timer_pages.create!(name: "Kitchen", slug: "kitchen", meta: { quicks_seeded: true })
      page.quick_buttons.create!(user: user, label: "Pizza: 425°", duration_seconds: 900)

      get "/kitchen"

      expect(board["quick_timers"]).to eq([
        {
          "id"          => page.quick_buttons.first.id,
          "label"       => "Pizza: 425°",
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

    it "sends each recipe's words rendered as the recipe page renders them" do
      create_recipe(
        "Porridge",
        tags:         ["kitchen"],
        ingredients:  "Glaze:\n* 2 tbsp honey",
        instructions: "> Thaw the ice cream\n* *Prep* a bowl\nhttps://example.com/oats",
      )

      get "/kitchen"

      recipe = board["recipes"].first
      expect(recipe["ingredients"]).to eq([{ "heading" => "Glaze" }, { "item" => "2 tbsp honey" }])
      expect(recipe["steps"].first).to eq("step" => nil, "tips" => ["Thaw the ice cream"])
      expect(recipe["steps"].second["step"]).to eq("<strong>Prep</strong> a bowl")
      expect(recipe["steps"].third["step"]).to include('href="https://example.com/oats"')
    end

    it "lists the household, the signed-in person first" do
      partner = join_household(create(:user, username: "chelsea"))

      get "/kitchen"

      expect(board["members"].pluck("id")).to eq([user.id, partner.id])
    end

    it "offers a timer only to the members the settings chose" do
      partner = join_household(create(:user, username: "chelsea"))
      child = join_household(create(:user, username: "kiddo"))
      get "/kitchen"

      patch "/kitchen/settings", params: { member_ids: [user.id, partner.id, 999_999] }, as: :json
      get "/kitchen"

      expect(board["members"].pluck("id")).to eq([user.id, partner.id])
      expect(board["household"].pluck("id")).to eq([user.id, partner.id, child.id])
    end

    it "turns the lights a kitchen chose before buttons into buttons" do
      user.timer_pages.create!(
        name: "Kitchen",
        slug: "kitchen",
        meta: { lights: ["light.lily_of_the_valley_lamp"] },
      )

      get "/kitchen"

      expect(board["buttons"]).to contain_exactly(
        a_hash_including("name" => "Lily Of The Valley Lamp", "service" => ["homeassistant", "toggle"]),
      )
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

    it "serves the recipes in the order they were dragged into, newer ones after by title" do
      pizza = create_recipe("Pizza", tags: ["kitchen"])
      apples = create_recipe("Apples", tags: ["kitchen"])
      tacos = create_recipe("Tacos", tags: ["kitchen"])

      settings!(recipe_order: [tacos.id, pizza.id])
      get "/kitchen"

      expect(board["recipes"].pluck("title")).to eq(["Tacos", "Pizza", "Apples"])
    end

    it "saves a soft-off choice from the list and ignores one that isn't" do
      expect(settings!(soft_off_minutes: 0)["soft_off_minutes"]).to eq(0)
      expect(settings!(soft_off_minutes: 7)["soft_off_minutes"]).to eq(0)
    end

  end

  describe "GET /kitchen/settings" do
    before { sign_in }

    it "is the kitchen's settings as a page of their own, with the same board" do
      get "/kitchen/settings"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-manage="true"')
      expect(board.keys).to include("quick_timers", "recipes", "buttons", "settings")
    end

    it "is linked from the recipes once there's a kitchen" do
      KitchenBoard.new(user).page
      host! "www.example.com"
      password = RequestAuthHelpers::PASSWORD
      post login_path, params: { user: { username: user.username, password: password } }
      get "/recipes"

      expect(response.body).to include("familiar.example.com/kitchen/settings")
    end
  end

  describe "the kitchen's recipes" do
    before {
      sign_in
      get "/kitchen"
    }

    it "offers the household's recipes it doesn't show yet, saying whose each is" do
      partner = join_household(create(:user, username: "chelsea"))
      create_recipe("Pizza", tags: ["kitchen"])
      create_recipe("Tacos", tags: ["dinner"], owner: partner)
      create_recipe("Apples", tags: [])
      create_recipe("A stranger's", tags: [], owner: create(:user))

      get "/kitchen/recipes"

      expect(response.parsed_body["recipes"].map { |choice| choice.slice("title", "from") }).to eq([
        { "title" => "Apples", "from" => nil },
        { "title" => "Tacos", "from" => partner.first_name },
      ])
    end

    it "puts one on the kitchen and takes it off again by its tag, keeping its other tags" do
      partner = join_household(create(:user, username: "chelsea"))
      tacos = create_recipe("Tacos", tags: ["dinner"], owner: partner)

      patch "/kitchen/recipes/#{tacos.id}", params: { shown: true }, as: :json
      expect(response.parsed_body["recipes"].pluck("title")).to eq(["Tacos"])
      expect(tacos.reload.tags).to eq(["dinner", "kitchen"])

      patch "/kitchen/recipes/#{tacos.id}", params: { shown: false }, as: :json
      expect(response.parsed_body["recipes"]).to eq([])
      expect(tacos.reload.tags).to eq(["dinner"])
    end

    it "leaves a recipe from outside the household alone" do
      stranger = create_recipe("Not ours", tags: [], owner: create(:user))
      stranger.update!(public: true)

      patch "/kitchen/recipes/#{stranger.id}", params: { shown: true }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(stranger.reload.tags).to eq([])
    end
  end

  describe "every open kitchen screen" do
    let(:redraws) { [] }

    before {
      allow(MonitorChannel).to receive(:broadcast_to) { |owner, message|
        redraws << owner.id if message.dig(:data, :changed)
      }
      sign_in
      get "/kitchen"
      redraws.clear
    }

    it "redraws when the settings, the pad or its order change, wherever from" do
      patch "/kitchen/settings", params: { soft_off_minutes: 0 }, as: :json
      expect(redraws).to eq([user.id])

      post "/kitchen/quick_timers", params: { name: "Rice", seconds: 900 }, as: :json
      expect(redraws).to eq([user.id, user.id])

      user.timer_pages.find_by(slug: "kitchen").quick_buttons.first.update!(label: "Toast")
      expect(redraws.size).to eq(3)
    end

    it "redraws across the household when a recipe for the kitchen changes, and not for others" do
      partner = join_household(create(:user, username: "chelsea"))
      partner_kitchen = partner.timer_pages.create!(name: "Kitchen", slug: "kitchen", meta: {})
      redraws.clear
      soup = create_recipe("Soup", tags: [], owner: partner)
      expect(redraws).to eq([])

      soup.update!(tags: ["kitchen"])
      expect(redraws).to contain_exactly(user.id, partner_kitchen.user_id)

      redraws.clear
      soup.update!(tags: [])
      expect(redraws).to contain_exactly(user.id, partner_kitchen.user_id)
    end

    it "doesn't redraw for a recipe sent to it, which is handed over on its own" do
      recipe = create_recipe("Curry", tags: [])
      sent = KitchenSend.send!(user: user, recipe: recipe)
      post "/kitchen/sent/#{sent[:key]}/taken"

      expect(redraws).to eq([])
    end
  end

  describe "the kitchen's buttons" do
    before {
      sign_in
      get "/kitchen"
    }

    def save!(id=nil, **button)
      if id
        patch "/kitchen/buttons/#{id}", params: { button: button }, as: :json
      else
        post "/kitchen/buttons", params: { button: button }, as: :json
      end
      response.parsed_body
    end

    it "adds one pointed at Home Assistant, saying what a press does to it" do
      saved = save!(name: "Pendants", entity_id: "light.kitchen_pendants", color: "#5AA9FF", icon: "💡")

      expect(saved["buttons"]).to contain_exactly(a_hash_including(
        "name"      => "Pendants",
        "entity_id" => "light.kitchen_pendants",
        "service"   => ["homeassistant", "toggle"],
        "toggles"   => true,
        "color"     => "#5AA9FF",
        "icon"      => "💡",
      ))
    end

    it "runs a scene rather than toggling it" do
      saved = save!(entity_id: "scene.dinner")

      expect(saved["buttons"].first).to include(
        "name"    => "Dinner",
        "service" => ["scene", "turn_on"],
        "toggles" => false,
      )
    end

    # Several buttons on one light, each setting it to its own level.
    it "sets a light to the brightness it holds instead of toggling it" do
      saved = save!(name: "Kitchen 50", entity_id: "light.kitchen_dimmer", level: "50")

      expect(saved["buttons"].first).to include(
        "service" => ["light", "turn_on"],
        "data"    => { "brightness_pct" => 50 },
        "level"   => 50,
        "toggles" => false,
      )
    end

    it "keeps toggling for a blank or impossible level, or something that isn't a light" do
      [
        { entity_id: "light.kitchen_dimmer", level: "" },
        { entity_id: "light.kitchen_dimmer", level: "250" },
        { entity_id: "switch.kettle", level: "50" },
      ].each do |button|
        saved = save!(**button)["buttons"].last

        expect(saved).to include("service" => ["homeassistant", "toggle"], "level" => nil), button.inspect
      end
    end

    it "refuses one that isn't pointed at something a button can run" do
      saved = save!(name: "Front door", entity_id: "lock.front")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(saved["error"]).to eq("Pick something in Home Assistant for this button.")
    end

    it "changes and removes them" do
      first = save!(name: "One", entity_id: "light.one")["buttons"].last["id"]
      second = save!(name: "Two", entity_id: "light.two")["buttons"].last["id"]

      renamed = save!(first, name: "Uno", entity_id: "light.one")
      expect(renamed["buttons"].pluck("name")).to eq(["Uno", "Two"])

      delete "/kitchen/buttons/#{second}"
      expect(response.parsed_body["buttons"].pluck("name")).to eq(["Uno"])
    end

    it "adds, changes and removes quick timers, a temperature in the name going on the circle" do
      post "/kitchen/quick_timers", params: { name: "Pizza 425°", seconds: 900 }, as: :json
      pizza = response.parsed_body["quick_timers"].last
      expect(pizza).to include("name" => "Pizza", "temperature" => "425°", "seconds" => 900)

      rename = { name: "Rolls", seconds: 540 }
      patch "/kitchen/quick_timers/#{pizza["id"]}", params: rename, as: :json
      rolls = response.parsed_body["quick_timers"].last
      expect(rolls).to include("name" => "Rolls", "seconds" => 540)

      post "/kitchen/quick_timers", params: { name: "Never", seconds: 0 }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      delete "/kitchen/quick_timers/#{pizza["id"]}"
      expect(response.parsed_body["quick_timers"].pluck("name")).not_to include("Rolls")
    end

    it "keeps quick timers and buttons in one order, newer ones after it" do
      eggs = board["quick_timers"].first["id"]
      lamp = save!(name: "Lamp", entity_id: "light.lamp")["buttons"].last["id"]

      post "/kitchen/pad/order", params: { keys: ["button:#{lamp}", "quick:#{eggs}"] }, as: :json
      expect(response.parsed_body["pad_order"].first(2)).to eq(["button:#{lamp}", "quick:#{eggs}"])

      fan = save!(name: "Fan", entity_id: "fan.kitchen")["buttons"].last["id"]
      expect(response.parsed_body["pad_order"].last).to eq("button:#{fan}")
    end

    it "presses one through the server's own Home Assistant when the tablet can't" do
      id = save!(entity_id: "light.kitchen_pendants")["buttons"].first["id"]
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      allow(RestClient::Request).to receive(:execute)

      post "/kitchen/buttons/#{id}/press"

      expect(response).to have_http_status(:no_content)
      expect(RestClient::Request).to have_received(:execute).with(a_hash_including(
        method:  :post,
        url:     "http://hass.local:8123/api/services/homeassistant/toggle",
        payload: { entity_id: "light.kitchen_pendants" }.to_json,
      ))
    end

    it "presses a level button with its brightness" do
      id = save!(entity_id: "light.kitchen_dimmer", level: "10")["buttons"].first["id"]
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      allow(RestClient::Request).to receive(:execute)

      post "/kitchen/buttons/#{id}/press"

      expect(RestClient::Request).to have_received(:execute).with(a_hash_including(
        url:     "http://hass.local:8123/api/services/light/turn_on",
        payload: { entity_id: "light.kitchen_dimmer", brightness_pct: 10 }.to_json,
      ))
    end
  end

  describe "GET /kitchen/hass_entities" do
    before { sign_in }

    it "offers what a button can point at, matching every word typed" do
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      states = [
        { entity_id: "light.kitchen", state: "on", attributes: { friendly_name: "Kitchen" } },
        { entity_id: "light.porch", state: "off", attributes: { friendly_name: "Porch" } },
        { entity_id: "sensor.kitchen_temp", state: "70", attributes: { friendly_name: "Kitchen Temp" } },
        { entity_id: "scene.kitchen_dinner", state: "scening", attributes: { friendly_name: "Dinner" } },
      ]
      answer = instance_double(RestClient::Response, body: states.to_json)
      allow(RestClient::Request).to receive(:execute).and_return(answer)

      get "/kitchen/hass_entities", params: { q: "kitchen" }

      expect(response.parsed_body["entities"]).to eq([
        { "entity_id" => "light.kitchen", "name" => "Kitchen", "state" => "on" },
        { "entity_id" => "scene.kitchen_dinner", "name" => "Dinner", "state" => "scening" },
      ])
    end

    it "offers nothing until something is typed" do
      allow(RestClient::Request).to receive(:execute)

      get "/kitchen/hass_entities"

      expect(response.parsed_body["entities"]).to eq([])
      expect(RestClient::Request).not_to have_received(:execute)
    end

    it "offers nothing when Home Assistant can't be reached" do
      allow(Dispel::Devices::Hass).to receive(:connection).and_return(["http://hass.local:8123", {}])
      allow(RestClient::Request).to receive(:execute).and_raise(Errno::ECONNREFUSED)

      get "/kitchen/hass_entities", params: { q: "kitchen" }

      expect(response.parsed_body["entities"]).to eq([])
    end
  end

  def join_household(member)
    household_id = ChoreHouseholdMembership.find_by(user_id: user.id)&.chore_household_id ||
      user.chore_household_id || create(:chore_household, owner_user: user).id
    user.update!(chore_household_id: household_id)
    member.update!(chore_household_id: household_id)
    member
  end

  def create_recipe(title, tags:, timers: nil, owner: user, **text)
    Recipe.create!(user: owner, title: title, tags: tags, timers: timers, public: false, **text)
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

  describe "the Menu tab" do
    before { sign_in }

    it "saves a meal dealt from the deck and answers with today and a fresh deck" do
      salmon = MenuDish.create!(user: Menu.owner(user), name: "Salmon", meals: %w[dinner])
      today = Menu.today(user)

      patch "/kitchen/menu/meal", params: { date: today.iso8601, meal: :dinner, dish_id: salmon.id }, as: :json

      answer = response.parsed_body
      expect(answer["days"].pluck("date")).to eq([today.iso8601])
      expect(answer["deck"]["dinner"].keys).to contain_exactly("unset", "1", "2", "3")
      expect(Menu.meals(user).find_by(date: today, meal: :dinner).dish).to eq(salmon)
    end

    it "hands the tablet a timer a Familiar started for the kitchen" do
      timer = Sidekiq::Testing.fake! {
        Familiar::Timers.create!(user: user, seconds: 600, label: "Pasta", metadata: { kitchen: true })
      }

      get "/kitchen/data"

      expect(response.parsed_body["timers"]).to contain_exactly(include("id" => timer.id, "name" => "Pasta"))
    end
  end
end
