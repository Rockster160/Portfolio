require "rails_helper"

RSpec.describe "Action events" do
  let(:user) { create(:user) }

  before { sign_in(user) }

  it "offers an undo only for an event whose log can still be undone", :aggregate_failures do
    Interaction.open(user, source: :app, label: "log Coffee") {
      ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current, data: {})
    }
    ActionEvent.create!(user: user, name: "Tea", timestamp: 1.minute.ago, data: {})
    logged = Interaction.find_by!(label: "log Coffee")

    get action_events_path

    expect(response.body.scan(">Undo<").size).to eq(1)
    expect(response.body).to include(interaction_dispel_path(logged))

    Dispel.revert!(logged)
    get action_events_path

    expect(response.body).not_to include(">Undo<")
  end
end
