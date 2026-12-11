require "rails_helper"

# A Shortcut's invoke action can hand over exactly one string. Reading
# the attunement grammar back out of it is the only way that string carries a
# payload — see Arcana::InvokeString.
RSpec.describe "POST /arcana/invoke with an attunement-shaped string", type: :request do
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
