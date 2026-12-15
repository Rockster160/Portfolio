require "rails_helper"

RSpec.describe ActionEventsController, type: :controller do
  let(:user) { create(:user) }

  before { sign_in user }

  describe "GET #latest" do
    it "returns the most-recent timestamp per query, scoped to current user" do
      ActionEvent.create!(user: user, name: "P", timestamp: 10.days.ago)
      newest = ActionEvent.create!(user: user, name: "P", timestamp: 1.day.ago)
      ActionEvent.create!(user: create(:user), name: "P", timestamp: 1.hour.ago)
      ActionEvent.create!(user: user, name: "Haircut", timestamp: 3.days.ago)

      get :latest, params: { queries: ["name::P", "name::Haircut", "name::Nope"] }, format: :json

      body = JSON.parse(response.body)
      expect(Time.parse(body["name::P"])).to be_within(1.second).of(newest.timestamp)
      expect(body["name::Haircut"]).to be_present
      expect(body["name::Nope"]).to be_nil
    end

    it "returns empty hash when no queries provided" do
      get :latest, format: :json
      expect(JSON.parse(response.body)).to eq({})
    end
  end

  # Edits made on the events page owe the same side effects as ones made through Arcana and
  # Familiar, so the dashboard's Caffeine bar follows a drink added or deleted here.
  describe "notifying" do
    before do
      allow(::Arcana).to receive(:invoke)
      allow(::ActionEventBroadcastWorker).to receive(:perform_async)
      allow(::RecentEventsBroadcast).to receive(:call)
      allow(::SpendingHealth).to receive(:refresh!)
    end

    it "republishes the spending cell when a drink is deleted" do
      drink = ActionEvent.create!(
        user:      user,
        name:      "Drink",
        timestamp: Time.current,
        data:      { "Caffeine" => 200 },
      )

      delete :destroy, params: { id: drink.id }

      expect(ActionEvent.exists?(drink.id)).to be(false)
      expect(::SpendingHealth).to have_received(:refresh!)
      expect(::Arcana).to have_received(:invoke).with(user, :event, anything, anything)
    end

    it "leaves the spending cell alone for an event with no caffeine" do
      event = ActionEvent.create!(user: user, name: "Pullups", timestamp: Time.current)

      delete :destroy, params: { id: event.id }

      expect(::SpendingHealth).not_to have_received(:refresh!)
    end

    it "republishes the spending cell when a drink is added" do
      post :create, params: { name: "Drink", data: '{"Caffeine": 200}' }, format: :json

      expect(response).to have_http_status(:ok)
      expect(::SpendingHealth).to have_received(:refresh!)
    end

    it "only edits the signed-in user's events" do
      theirs = ActionEvent.create!(user: create(:user), name: "Drink", timestamp: Time.current)

      patch :update, params: { id: theirs.id, name: "Mine now" }, format: :json

      expect(theirs.reload.name).to eq("Drink")
    end
  end
end
