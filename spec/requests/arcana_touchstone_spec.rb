require "rails_helper"

RSpec.describe "Spell short links and touchstones", type: :request do
  let(:user) { User.me }
  let(:password) { "password123" }
  let(:spell) {
    user.spells.create!(
      name:       "Porch Lights",
      attunement: "porch_lights",
      code:       <<~ARCANA.strip,
        ok = Universal.print("ran")::String
      ARCANA
    )
  }

  before do
    allow(::Arcana::Casting).to receive(:async_call)
    user.update!(password: password, password_confirmation: password)
    post "/login", params: { user: { username: user.username, password: password } }
    # After signing in: Rack::Attack counts logins in whatever cache it sees first
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  it "gives every new spell a letters-only short key" do
    expect(spell.short_key).to match(/\A[A-HJ-NP-Z]{4}\z/)
  end

  it "opens the invoke page by short key, in any case, and by the old numeric id" do
    get "/s/#{spell.short_key.downcase}"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(spell.touchstone_url)

    get "/arcana/spells/#{spell.id}"
    expect(response.body).to include(%(data-url="https://#{spell.short_url}"), %(data-url="https://#{spell.touchstone_url}"))

    get "/s/#{spell.id}"
    expect(response).to have_http_status(:ok)
  end

  it "still sends a long share token to the timer share" do
    get "/t/#{SecureRandom.urlsafe_base64(16)}"
    expect(response).to have_http_status(:gone)
  end

  it "runs nothing on the GET, and once per pass on the POST" do
    get "/r/#{spell.short_key}"
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(::Arcana::Casting).not_to have_received(:async_call)

    pass = response.body[/pass=("[^"]+")/, 1].then { |json| JSON.parse(json) }
    post "/r/#{spell.short_key}", params: { once: pass }
    expect(response).to have_http_status(:ok)
    expect(::Arcana::Casting).to have_received(:async_call).with(
      user, spell.code, { execute: true }, spell: spell, auth: :cast, auth_id: user.id
    ).once

    post "/r/#{spell.short_key}", params: { once: pass }
    expect(response).to have_http_status(:conflict)

    get "/r/#{spell.short_key}", params: { once: pass }
    expect(response.body).not_to include("<script>")
    expect(::Arcana::Casting).to have_received(:async_call).once
  end

  it "hands every open a fresh pass" do
    get "/r/#{spell.short_key}"
    first = response.body[/pass=("[^"]+")/, 1]
    get "/r/#{spell.short_key}"
    expect(response.body[/pass=("[^"]+")/, 1]).not_to eq(first)
  end

  it "refuses a pass for another spell, and a made-up one" do
    other = user.spells.create!(name: "Other", attunement: "other", code: "")
    get "/r/#{other.short_key}"
    pass = JSON.parse(response.body[/pass=("[^"]+")/, 1])

    post "/r/#{spell.short_key}", params: { once: pass }
    expect(response).to have_http_status(:gone)
    post "/r/#{spell.short_key}", params: { once: "nope" }
    expect(response).to have_http_status(:gone)
    expect(::Arcana::Casting).not_to have_received(:async_call)
  end

  context "when the spell is shared with someone else" do
    let(:friend) { create(:user) }

    before do
      spell.shared_spells.create!(user: friend)
      delete "/logout"
      post "/login", params: { user: { username: friend.username, password: "password123" } }
    end

    it "opens their invoke page and runs on their scan, as the owner" do
      get "/s/#{spell.short_key}"
      expect(response).to have_http_status(:ok)

      get "/r/#{spell.short_key}"
      pass = JSON.parse(response.body[/pass=("[^"]+")/, 1])
      post "/r/#{spell.short_key}", params: { once: pass }

      expect(response).to have_http_status(:ok)
      expect(::Arcana::Casting).to have_received(:async_call).with(
        user, spell.code, { execute: true }, spell: spell, auth: :cast, auth_id: friend.id
      ).once
    end
  end

  it "finds nothing for someone it isn't shared with" do
    stranger = create(:user)
    delete "/logout"
    post "/login", params: { user: { username: stranger.username, password: "password123" } }

    get "/r/#{spell.short_key}"
    expect(response).not_to have_http_status(:ok)
    expect(::Arcana::Casting).not_to have_received(:async_call)
  end

  it "answers a prefetch with nothing" do
    get "/r/#{spell.short_key}", headers: { "Sec-Purpose" => "prefetch;prerender" }
    expect(response).to have_http_status(:no_content)
  end

  it "shows the spell's note as a link on its scan page and its button page" do
    spell.update!(cast_note: "[Order more](https://www.amazon.com/dp/B086TYJYHS)")
    link = %(<a href="https://www.amazon.com/dp/B086TYJYHS")

    get "/r/#{spell.short_key}"
    expect(response.body).to include(link)
    get "/s/#{spell.short_key}"
    expect(response.body).to include(link)
  end

  it "saves the note from the spell's settings" do
    patch "/arcana/spells/#{spell.id}", params: { spell: { cast_note: "Reorder when low" } }

    expect(spell.reload.cast_note).to eq("Reorder when low")
  end

  it "does not auto-run a spell that needs inputs" do
    spell.update!(attunement: "sigil(name:String)")
    get "/r/#{spell.short_key}"
    expect(response.body).not_to include("<script>")
  end
end
