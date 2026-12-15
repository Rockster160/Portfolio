require "rails_helper"

RSpec.describe "Addresses from before the Arcana and Familiar names", type: :request do
  renamed = {
    "/jil/tasks/5"                      => "/arcana/spells/5",
    "/jil/task_folders/2"               => "/arcana/tomes/2",
    "/jil/cache"                        => "/arcana/crystals",
    "/jil/secrets"                      => "/arcana/ciphers",
    "/jil/gpt"                          => "/arcana/oracles",
    "/jil/executions/9"                 => "/arcana/logs/9",
    "/jil/classes/4"                    => "/arcana/archetypes/4",
    "/jil/objects/4"                    => "/arcana/instances/4",
    "/jil/p/7"                          => "/arcana/scrolls/7",
    "/jil/f/7"                          => "/arcana/forms/7",
    "/jil/t/ABC"                        => "/arcana/s/ABC",
    "/jil/trigger/phone"                => "/arcana/invoke/phone",
    "/webhooks/jil/3f2a"                => "/arcana/cast/3f2a",
    "/jil/3f2a"                         => "/arcana/3f2a",
    "/jil"                              => "/arcana",
    "/schedules/12"                     => "/arcana/vows/12",
    "/prompts/3"                        => "/summons/3",
    "/t/AB12"                           => "/s/AB12",
    "/jarvis"                           => "/speak",
    "/jarvis/command"                   => "/speak",
    "/jarvis/list_builders/3"           => "/stock/3",
    "/jarvis/meal_builders/3"           => "/meals/3",
    "/jarvis/list_builders"             => "/stock",
    "/jarvis/list_builders/drinks.json" => "/stock/drinks.json",
    "/jarvis/meal_builders"             => "/meals",
    "/jarvis/meal_builders/food/edit"   => "/meals/food/edit",
    "/buddy/routines/2/run"             => "/familiar/rituals/2/run",
    "/buddy/alerts/2/dismiss"           => "/familiar/omens/2/dismiss",
    "/buddy/timers/2/pause"             => "/familiar/timers/2/pause",
    "/byte/messages"                    => "/familiar/messages",
    "/byte/board/items"                 => "/familiar/hearth/items",
    "/byte/board/task_buttons/order"    => "/familiar/hearth/spell_buttons/order",
    "/byte/conversations/37/read"       => "/familiar/conversations/37/read",
    "/webhooks/byte/say"                => "/webhooks/familiar/say",
    "/jil/tasks/5/run"                  => "/arcana/spells/5/cast",
    "/jil/tasks/5/executions/2"         => "/arcana/spells/5/logs/2",
    "/jil/objects/4/fire"               => "/arcana/instances/4/shift",
    "/jil/classes/4/machines/state"     => "/arcana/archetypes/4/enchantments/form",
    "/activity/8/undo"                  => "/activity/8/dispel",
    "/activity/redo"                    => "/activity/recast",
    "/buddy/activity/8/undo"            => "/familiar/activity/8/dispel",
    "/byte/jil_drafts/6/undo"           => "/familiar/spell_drafts/6/dispel",
    "/system/memories"                  => "/system/lore",
    "/playground/jil"                   => "/playground/arcana",
    "/playground/byte"                  => "/playground/familiar",
    "/playground/jarvis"                => "/playground/speak",
  }

  it "sends a GET on to the new address, query and all", :aggregate_failures do
    renamed.each do |old, new|
      get "#{old}?a=1&b=two"

      expect(response).to have_http_status(:permanent_redirect), old
      expect(URI.parse(response.location).request_uri).to eq("#{new}?a=1&b=two"), old
    end
  end

  # A 308 keeps the method and the body, so a write still lands as a write.
  it "sends a write on with a 308, so the body comes along", :aggregate_failures do
    renamed.each do |old, new|
      post old, params: { data: "x" }

      expect(response).to have_http_status(:permanent_redirect), old
      expect(URI.parse(response.location).path).to eq(new), old
    end

    patch "/jarvis/list_builders/drinks/update_stock", params: { stock: { "Sprite Zero" => 12 } }
    expect(response).to have_http_status(:permanent_redirect)
    expect(response).to redirect_to("/stock/drinks/update_stock")
  end

  it "sends the byte host to the familiar host, path and all" do
    host! "byte.example.com"
    get "/board/4?x=1"
    expect(response).to have_http_status(:permanent_redirect)
    expect(response.location).to eq("http://familiar.example.com/board/4?x=1")
  end

  it "leaves a touchstone at /r/KEY" do
    get "/r/ABC"
    expect(response).not_to have_http_status(:permanent_redirect)
  end

  it "leaves a timer share's long token at /t/TOKEN" do
    get "/t/#{"a" * 24}"
    expect(response).not_to have_http_status(:permanent_redirect)
  end
end
