require "rails_helper"

RSpec.describe "Activity" do
  let(:user) { create(:user) }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  def log!(name)
    Interaction.open(user, source: :words, label: "log #{name}") {
      ActionEvent.create!(user: user, name: name, timestamp: Time.current, data: {})
    }
  end

  it "shows what each action changed and what it set off", :aggregate_failures do
    Interaction.open(user, source: :app) {
      Interaction.start(user, source: :buddy, label: "log Shower") {
        ActionEvent.create!(user: user, name: "Shower", timestamp: Time.current, data: {})
      }
    }

    get interactions_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("log Shower", "added Shower log")
  end

  it "undoes one from the page and offers it back", :aggregate_failures do
    event = log!("Coffee")
    interaction = Interaction.find_by!(label: "log Coffee")

    post interaction_undo_path(interaction)
    expect(flash[:notice]).to eq("Reverted log Coffee")
    expect(ActionEvent.exists?(event.id)).to be(false)

    get interactions_path
    expect(response.body).to include("Redo log Coffee")

    post interactions_redo_path
    expect(flash[:notice]).to eq("Redid log Coffee")
    expect(ActionEvent.exists?(event.id)).to be(true)
  end

  it "never undoes a request as its own target" do
    log!("Coffee")

    post interaction_undo_path(Interaction.find_by!(label: "log Coffee"))

    expect(Interaction.direct.where(undone_at: nil).joins(:effects)).to be_empty
  end
end
