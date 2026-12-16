require "rails_helper"

RSpec.describe RecipesController, type: :controller do
  describe "GET #print" do
    # Turned away from a Playground project, a page visit lands on its About page rather than a
    # login wall (see AuthHelper#redirect_to_about_page).
    it "sends an anonymous visitor or a guest to the About page, creating no guest user" do
      about = playground_project_path(PlaygroundProject.find(:recipes))

      expect { get :print, params: { slots: "" } }.not_to change(User, :count)
      expect(response).to redirect_to(about)

      sign_in User.create!(role: :guest)
      get :print, params: { slots: "" }
      expect(response).to redirect_to(about)
    end

    it "allows an authenticated (non-guest) user" do
      sign_in create(:user, role: :standard)

      get :print, params: { slots: "" }

      expect(response).to have_http_status(:ok)
    end

    describe "page slots" do
      render_views

      let(:user) { create(:user, role: :standard) }

      before { sign_in user }

      it "renders an owned page through the markdown, table included" do
        page = user.pages.create!(name: "Brine", content: "| Salt | Water |\n|---|---|\n| 1 tbsp | 1 cup |")

        get :print, params: { slots: "p#{page.id},,," }

        expect(response.body).to include("Brine")
        expect(response.body).to match(%r{<th>Salt</th>})
      end

      it "will not render someone else's page" do
        other = create(:user).pages.create!(name: "Secret", content: "nope")

        get :print, params: { slots: "p#{other.id},,," }

        expect(response.body).not_to include("Secret")
      end

      it "prints the kitchen card: a QR code to the recipes page, and recipes to add rows from" do
        user.recipes.create!(title: "Frozen Pizza", timers: <<~TIMERS)
          Detroit Deep Dish: 425° 15m
          Cauliflower Veggie | 425º | 12m |
          Pizza rest 5m
        TIMERS
        user.recipes.create!(title: "Pancakes")

        get :print, params: { slots: "k,,," }

        page = Nokogiri::HTML(response.body)
        options = page.css("[data-kitchen-add] option").to_h { |option| [option.text, option["value"]] }
        expect(options).to eq(
          "+ Recipe"     => "",
          "Frozen Pizza" => "Detroit Deep Dish: 425°-15m\nCauliflower Veggie: 425°-12m\nPizza rest: 5m",
        )
        expect(page.at_css("[data-kitchen-card] svg")).to be_present
      end

      it "lists pages in the picker" do
        user.pages.create!(name: "Brine", content: "x")

        get :print, params: { slots: "" }

        expect(response.body).to include("Brine")
      end
    end
  end

  describe "timer buttons" do
    render_views

    let(:user) { create(:user, role: :standard) }

    before { sign_in user }

    it "puts the recipe's timers at the top of its page as cards named for what they time" do
      recipe = user.recipes.create!(title: "Frozen Pizza", timers: "Detroit Deep Dish: 425° 15m\nRest 3m")

      get :show, params: { friendly_id: recipe.to_param }

      slots = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-kitchen-timers]")["data-slots"])
      expect(slots).to eq([
        { "name" => "Detroit Deep Dish", "seconds" => 900 },
        { "name" => "Rest", "seconds" => 180 },
      ])
    end

    it "puts each recipe's timers beside it on the recipes page" do
      user.recipes.create!(title: "Frozen Pizza", timers: "Detroit Deep Dish: 425° 15m")
      user.recipes.create!(title: "Rice pilaf", timers: "15m")

      get :index

      chips = Nokogiri::HTML(response.body).css("[data-kitchen-timer-chip]")
      expect(chips.map { |chip| [chip["data-name"], chip["data-seconds"], chip.text.squish] }).to eq([
        ["Detroit Deep Dish", "900", "Detroit Deep Dish 15m"],
        ["Rice pilaf", "900", "15m"],
      ])
    end
  end

  describe "tags" do
    render_views

    let(:user) { create(:user, role: :standard) }

    before { sign_in user }

    it "saves the tags typed into the form" do
      recipe = user.recipes.create!(title: "Rice Pilaf")

      patch :update, params: { friendly_id: recipe.to_param, recipe: { tag_list: "salmon, Side,  salmon" } }

      expect(recipe.reload.tags).to eq(["salmon", "Side"])
    end

    it "gives the recipes search each recipe's tags to match" do
      user.recipes.create!(title: "Rice Pilaf", tags: ["salmon", "side"])

      get :index

      row = Nokogiri::HTML(response.body).at_css(".list-item-container")
      expect(row["data-search-terms"]).to eq("salmon side")
    end
  end
end
