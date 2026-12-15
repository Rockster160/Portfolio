require "rails_helper"

# Invoking a scope over HTTP: from Home Assistant, a Shortcut or anything that
# can send a request, signed in by an API key or the account's own password.
RSpec.describe "Arcana invoke", type: :request do
  # A Shortcut's invoke action can hand over exactly one string. Reading
  # the attunement grammar back out of it is the only way that string carries a
  # payload — see Arcana::InvokeString.
  describe "an attunement-shaped string" do
    let(:user) { User.me }
    let!(:key) { user.api_keys.create!(name: "Shortcuts") }

    def fire(body)
      post("/arcana/invoke", params: body, headers: {
        "HTTP_AUTHORIZATION" => "Bearer #{key.key}",
        "CONTENT_TYPE"       => "application/json",
      })
    end

    # What actually reached Arcana, rather than what a spell made of it.
    def invoked(body)
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      fire(body)
      seen
    end

    # A term naming no key is dropped rather than turning the whole string into
    # the scope; it still names the scope it meant.
    it "reads the attunement grammar out of the string" do
      [
        ['{"scope":"garage:direction:open"}', [["garage", { "direction" => "open" }]]],
        ['{"scope":"garage direction:open"}', [["garage", { "direction" => "open" }]]],
        ['{"scope":"battery phone:value:70"}', [["battery", { "phone" => { "value" => "70" } }]]],
        ['{"scope":"watch-action a:b:c d:e"}', [["watch-action", { "a" => { "b" => "c" }, "d" => "e" }]]],
        ['{"scope":"note body:\"hello there\""}', [["note", { "body" => "hello there" }]]],
        ['{"scope":"link url:https\\\\://example.com"}', [["link", { "url" => "https://example.com" }]]],
        ['{"scope":"garage open"}', [["garage", {}]]],
        ['{"scope":"watch-action"}', [["watch-action", {}]]],
        ['{"scope":"garage:direction:open","data":{"direction":"close"}}', [["garage", { "direction" => "close" }]]],
        ['{"scope":"garage:direction:open","source":"watch"}', [["garage", { "source" => "watch", "direction" => "open" }]]],
      ].each do |body, expected|
        expect(invoked(body)).to eq(expected), body
      end
    end

    it "reads a JSON body sent as a text/plain File" do
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      post("/arcana/invoke", params: '{"scope":"tv-mute","source":"watch"}', headers: {
        "HTTP_AUTHORIZATION" => "Bearer #{key.key}",
        "CONTENT_TYPE"       => "text/plain",
      })

      expect(seen).to eq([["tv-mute", { "source" => "watch" }]])
    end

    it "takes the invocation from a GET query, with no body" do
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      get("/arcana/invoke", params: { scope: "garage:direction:open" }, headers: {
        "HTTP_AUTHORIZATION" => "Bearer #{key.key}",
      })

      expect(response).to have_http_status(:ok)
      expect(seen).to eq([["garage", { "direction" => "open" }]])
    end

    it "takes a whole JSON payload from a GET's json param" do
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      get(
        "/arcana/invoke",
        params:  { json: '{"scope":"tv-mute","source":{"device":"watch"}}' },
        headers: { "HTTP_AUTHORIZATION" => "Bearer #{key.key}" },
      )

      expect(seen).to eq([["tv-mute", { "source" => { "device" => "watch" } }]])
    end

    it "refuses a GET carrying no credentials" do
      allow(Arcana).to receive(:invoke)
      get("/arcana/invoke", params: { scope: "tv-mute" })

      expect(response).to have_http_status(:no_content)
      expect(Arcana).not_to have_received(:invoke)
    end

    it "leaves the path form alone, body and all" do
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      post("/arcana/invoke/battery", params: '{"battery":{"watch":{"value":70}}}', headers: {
        "HTTP_AUTHORIZATION" => "Bearer #{key.key}",
        "CONTENT_TYPE"       => "application/json",
      })

      expect(seen).to eq([["battery", { "battery" => { "watch" => { "value" => 70 } } }]])
    end

    it "reaches a spell attuned to the scope, carrying the payload" do
      user.spells.create!(
        name:       "String Payload Attunement",
        attunement: "stringpayload:direction:/^(?<direction>open|close)$/",
        enabled:    true,
        code:       "d = Universal.input_data()::Hash\nout = d.get(\"direction\")::String\n",
      )

      expect { fire('{"scope":"stringpayload:direction:open"}') }.to(
        change { user.cast_logs.count }.by(1),
      )
      expect(response).to have_http_status(:ok)

      cast_log = user.cast_logs.last
      expect(cast_log.invoked_scope).to eq("stringpayload")
      expect(cast_log.input_data["direction"]).to eq("open")
      expect(cast_log.input_data.dig("named_captures", "direction")).to eq("open")
    end
  end

  # Home Assistant's `rest_command` gives up after a timeout and re-sends while the
  # work behind an invocation is still running inline, so a payload that carries its
  # own moment is claimed once and a re-delivery of it is dropped.
  describe "arriving twice" do
    let(:user) { User.me }
    let!(:key) { user.api_keys.create!(name: "Shortcuts") }

    let(:press) {
      {
        device_id:   "8851af40327d79bf751c82ddc9835070",
        device_name: "Whisper Nap Button",
        pressed_at:  "2026-09-08 03:58:32.332083+00:00",
        button_id:   "28:2c:02:bf:ff:e8:fb:3c",
        battery:     "83.5",
        type:        "hold",
      }
    }

    def fire(payload, scope: "hass-button")
      post("/arcana/invoke/#{scope}", params: payload.to_json, headers: {
        "HTTP_AUTHORIZATION" => "Bearer #{key.key}",
        "CONTENT_TYPE"       => "application/json",
      })
    end

    def scopes_reaching_arcana
      seen = []
      allow(Arcana).to receive(:invoke) { |_u, scope, data, **| seen << [scope, data] }
      yield
      seen
    end

    # The claim is a cache write, and the test store is a null store that keeps
    # nothing — so there is no claim to lose a race to unless a real one is here.
    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it "runs the press once when the identical payload is delivered again" do
      seen = scopes_reaching_arcana do
        fire(press)
        fire(press)
      end

      expect(seen.length).to eq(1)
      expect(seen.first.first).to eq("hass-button")
      expect(response).to have_http_status(:ok)
    end

    # A second, real press has its own moment, a hold differs from a click at the
    # same instant, and a payload with no moment in it has nothing to key on.
    it "runs both deliveries when they are distinct events", :aggregate_failures do
      [
        [press, press.merge(pressed_at: "2026-09-08 03:59:11.006512+00:00"), "hass-button"],
        [press, press.merge(type: "click"), "hass-button"],
        [{ direction: "open" }, { direction: "open" }, "garage"],
      ].each do |first, second, scope|
        Rails.cache.clear
        seen = scopes_reaching_arcana do
          fire(first, scope: scope)
          fire(second, scope: scope)
        end

        expect(seen.length).to eq(2), "#{first} then #{second}"
      end
    end
  end

  describe "with HTTP Basic auth" do
    let(:user) { User.me }
    let(:password) { "password123" }
    let(:basic_auth) { Base64.encode64("#{user.username}:#{password}").strip }
    let(:auth_headers) { { "Authorization" => "Basic #{basic_auth}" } }

    before do
      user.update!(password: password, password_confirmation: password)
      user.spells.destroy_all
    end

    it "casts the spell attuned to the scope" do
      user.spells.create!(
        name:       "Basic Auth Attunement",
        attunement: "basic_auth_demo",
        enabled:    true,
        code:       <<~ARCANA.strip,
          ok = Universal.print("ran")::String
        ARCANA
      )

      expect {
        post "/arcana/invoke/basic_auth_demo",
          params: { payload: { foo: "bar" } },
          headers: auth_headers, as: :json
      }.to change { user.cast_logs.count }.by(1)

      expect(response).to have_http_status(:ok)
      cast_log = user.cast_logs.last
      expect(cast_log.invoked_scope).to eq("basic_auth_demo")
      expect(cast_log.auth_type).to eq("userpass")
      expect(cast_log.auth_type_id).to eq(user.id)
    end
  end
end
