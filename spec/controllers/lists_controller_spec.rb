require "rails_helper"

RSpec.describe ListsController, type: :controller do
  let(:user) { FactoryBot.create(:user) }
  let!(:list) { FactoryBot.create(:list, user: user) }

  before { sign_in user }

  describe "GET #index" do
    it "returns a successful response" do
      get :index
      expect(response).to be_successful
    end

    context "with shared lists" do
      render_views

      let(:friend) { FactoryBot.create(:user) }
      let!(:given) { FactoryBot.create(:list, name: "Given", user: friend) }

      before do
        FactoryBot.create(:user_list, user: friend, list: list, is_owner: false)
        FactoryBot.create(:user_list, user: user, list: given, is_owner: false)
        FactoryBot.create(:list, name: "Private", user: user)
      end

      def row_for(name)
        Nokogiri::HTML(response.body).css(".list-item").find { |row|
          row.at_css(".item-name").text == name
        }
      end

      it "marks each list by whether it is shared, and which way" do
        get :index

        expect(row_for(list.name.titleize).at_css(".list-sharing").text.strip).to eq("Shared")
        expect(row_for("Given").at_css(".list-sharing").text.strip).to eq("Shared with you")
        expect(row_for("Private").at_css(".list-sharing")).to be_nil
      end
    end
  end

  describe "GET #show" do
    it "returns a successful response" do
      get :show, params: { id: list.id }
      expect(response).to be_successful
    end
  end

  describe "POST #create" do
    it "creates a new list" do
      expect {
        post :create, params: { list: { name: "Test List" } }
      }.to change(List, :count).by(1)
    end
  end

  describe "PATCH #update" do
    it "updates the list" do
      patch :update, params: { id: list.id, list: { name: "Updated" } }
      expect(list.reload.name).to eq("Updated")
    end
  end

  describe "DELETE #destroy" do
    it "removes the list" do
      expect {
        delete :destroy, params: { id: list.id }
      }.to change(List, :count).by(-1)
    end
  end
end
