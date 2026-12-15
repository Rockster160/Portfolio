require "rails_helper"

RSpec.describe "Section favicons", type: :request do
  let(:user) { User.me }

  before do
    sign_in(user)
  end

  def icon_dir
    response.body[%r{rel="shortcut icon" href="(/[a-z_]+)/favicon\.ico}, 1]
  end

  # Each section wears its own icon set; everywhere else keeps the default.
  it "gives each section's pages its own icon, and the rest the default", :aggregate_failures do
    touch_icons = {
      "/random" => "/random_favicon/apple-touch-icon.png",
      "/quests" => "favicon/apple-touch-icon",
    }
    {
      "/arcana"         => "/arcana_favicon",
      "/arcana/logs"    => "/arcana_favicon",
      "/arcana/ciphers" => "/arcana_favicon",
      "/arcana/health"  => "/arcana_favicon",
      "/stock"          => ListBuilder.favicon_dir,
      "/stock/new"      => ListBuilder.favicon_dir,
      "/meals"          => MealBuilder.favicon_dir,
      "/meals/new"      => MealBuilder.favicon_dir,
      "/random"         => "/random_favicon",
      "/quests"         => nil,
    }.each do |path, dir|
      get path

      expect(response).to have_http_status(:ok), path
      expect(icon_dir).to eq(dir), path
      expect(response.body).to include(touch_icons[path]), path if touch_icons.key?(path)
    end
  end
end
