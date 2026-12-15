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

      it "lists pages in the picker" do
        user.pages.create!(name: "Brine", content: "x")

        get :print, params: { slots: "" }

        expect(response.body).to include("Brine")
      end
    end
  end
end
