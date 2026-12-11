require "rails_helper"

RSpec.describe "Archetypes", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
        enchantments: [
          { name: "sleep", forms: ["awake", "napping", "overnight"] },
          { name: "place", forms: ["home", "gone"] },
        ],
        shifts:       [
          {
            name:   "nap_toggle",
            routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          {
            name:   "leave",
            routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }],
          },
        ],
        signs:        [
          { name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] },
        ],
        timers:       [
          { name: "wake", while: "napping", at: { amount: "nap_length" } },
          { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
        ],
      },
    )
  }
  let!(:whisper) {
    Enchantments::Engine.create!(user, pet, "Whisper", forms: { sleep: "napping" })
  }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  def patch_definition(definition, archetype: pet, **extra)
    patch arcana_archetype_path(archetype), params: { definition: definition, **extra }.to_json, headers: {
      "Content-Type" => "application/json",
      "Accept"       => "application/json",
    }
  end

  it "lists archetypes with their instances' forms" do
    get arcana_archetypes_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Pet", "Whisper", "napping")
  end

  it "renders the archetype page with the editor's methods grouped by where they come from" do
    get arcana_archetype_path(pet)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("In the Arcana editor", "From the enchantment", "sleep_form")
    expect(response.body).to include("nap_toggle!")
    expect(response.body).to include("Copy as Arcana", "Archetype.define(&quot;Pet&quot;")
  end

  it "draws an enchantment with the instance's form and the spells attuned to it as Arcana blocks" do
    spell = create(
      :spell,
      user:       user,
      name:       "Whisper Napped",
      attunement: "enchantment::Whisper on::napping",
      code:       "said = Universal.print(\"Asleep\")::String",
    )
    get enchantment_arcana_archetype_path(pet, enchantment: "sleep", form: "napping")
    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include("ench-node-current", "Whisper Napped")
    expect(body).to include("enchantment::Whisper on::napping")
    expect(body).to include("Universal", "Asleep", arcana_spell_path(spell))
    expect(body).to include(new_arcana_spell_path(attunement: "enchantment::Whisper off::napping"))
    expect(body).to include("enchantment::Whisper timer::take_cover", "sign · asleep")
  end

  it "saves a changed definition and answers with it normalized" do
    definition = pet.definition.deep_dup
    definition["shifts"][0]["cooldown"] = 90
    definition["timers"][0]["every"] = "nap_length"
    patch_definition(definition)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("definition", "shifts", 0, "cooldown")).to eq(90)
    expect(pet.reload.spec.shift("nap_toggle")["cooldown"]).to eq(90)
    expect(pet.spec.timer("wake")["every"]).to eq("nap_length")
  end

  it "refuses a definition that doesn't hold together and keeps the saved one" do
    definition = pet.definition.deep_dup
    definition["shifts"][0]["routes"][0]["to"] = "nowhere"
    patch_definition(definition)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["errors"]).to include(a_string_including("nowhere"))
    expect(pet.reload.spec.shift("nap_toggle")["routes"].pluck("to")).to eq(["napping", "awake"])
  end

  it "follows a renamed form everywhere the definition reads it" do
    definition = pet.definition.deep_dup
    definition["enchantments"][0]["forms"][1]["name"] = "dozing"
    patch_definition(definition, rename: { kind: :form, from: "napping", to: "dozing" })
    expect(response).to have_http_status(:ok)
    spec = pet.reload.spec
    expect(spec.timer("wake")["while"]).to eq("dozing")
    expect(spec.sign("asleep")["parts"].pluck("is")).to eq(["dozing", "overnight"])
    expect(spec.shift("leave")["routes"].pluck("from")).to eq(["home", "dozing"])
  end

  it "carries a rename into an instance's own signs and timers" do
    whisper.update!(
      definition: {
        signs:  [{ name: "dozing", parts: [{ is: "napping" }] }],
        timers: [{ name: "nudge", while: "napping", at: { amount: "1h" } }],
      },
    )
    definition = pet.definition.deep_dup
    definition["enchantments"][0]["forms"][1]["name"] = "dozing_off"
    patch_definition(definition, rename: { kind: :form, from: "napping", to: "dozing_off" })
    expect(response).to have_http_status(:ok)
    own = whisper.reload.definition
    expect(own.dig("signs", 0, "parts", 0, "is")).to eq("dozing_off")
    expect(own.dig("timers", 0, "while")).to eq("dozing_off")
  end

  it "refuses a change that would strand an instance's own sign, naming the instance" do
    whisper.update!(definition: { signs: [{ name: "dozing", parts: [{ is: "overnight" }] }] })
    definition = pet.definition.deep_dup
    definition["enchantments"][0]["forms"].pop
    definition["signs"][0]["parts"].pop
    patch_definition(definition)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["errors"]).to include(a_string_including("Whisper:", "overnight"))
    expect(pet.reload.spec.form_names).to include("overnight")
  end

  it "refuses an archetype name Arcana already reads as one of its own" do
    post arcana_archetypes_path, params: { name: "ContactData", kind: "standard" }
    expect(response).to redirect_to(arcana_archetypes_path)
    expect(flash[:alert]).to include("already taken by an Arcana class")
    expect(user.archetypes.find_by(name: "ContactData")).to be_nil
  end

  it "removes what only made sense with a removed form" do
    patch_definition(pet.definition, prune: { kind: :form, name: "napping" })
    expect(response).to have_http_status(:ok)
    spec = pet.reload.spec
    expect(spec.form_names).not_to include("napping")
    expect(spec.timers).to be_empty
    expect(spec.shift("nap_toggle")).to be_nil
    expect(spec.sign("asleep")["parts"].pluck("is")).to eq(["overnight"])
  end

  it "opens an empty archetype and takes its first enchantment" do
    post arcana_archetypes_path, params: { name: "Box", kind: "standard" }
    box = user.archetypes.find_by(name: "Box")
    expect(response).to redirect_to(arcana_archetype_path(box))
    get arcana_archetype_path(box)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("+ Enchantment", "First form")

    patch_definition({ enchantments: [{ name: "lid", forms: [{ name: "shut" }] }] }, archetype: box)
    expect(response).to have_http_status(:ok)
    expect(box.reload.spec.form_names).to eq(["shut"])
  end

  it "draws an archetype of only a trait and a method as complete, its method in the editor list" do
    create(:spell, user: user, name: "Greet", attunement: "sigil(String:Who)::String", code: "")
    host = user.archetypes.create!(
      name:       "Host",
      definition: {
        traits:  [{ name: "greeting", type: "string", default: "Hi" }],
        methods: [{ name: "greet", spell: "Greet", on: "instance" }],
      },
    )
    get arcana_archetype_path(host)
    expect(response).to have_http_status(:ok)
    body = response.body
    editor = body[/In the Arcana editor.*?<\/section>/m]
    expect(editor).to include("From methods", "greet", "Who")
    expect(body.index(">Methods<")).to be < body.index(">Enchantments<")
    expect(body).not_to include(">Signs<", "Shifts across enchantments")
  end

  it "opens an enchantment with no forms yet and takes its first one" do
    post arcana_archetypes_path, params: { name: "Gate", kind: "enchantment" }
    gate = user.archetypes.find_by(name: "Gate")
    expect(response).to redirect_to(enchantment_arcana_archetype_path(gate, enchantment: "form"))
    get enchantment_arcana_archetype_path(gate, enchantment: "form")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("+ Form")
    expect(response.body).not_to include("ench-diagram-wrap")

    patch_definition({ enchantments: [{ name: "form", forms: [{ name: "closed" }] }] }, archetype: gate)
    expect(response).to have_http_status(:ok)
    get enchantment_arcana_archetype_path(gate, enchantment: "form")
    expect(response.body).to include("ench-diagram-wrap", "closed")
  end

  it "labels every field and gives durations the shared box" do
    get enchantment_arcana_archetype_path(pet, enchantment: "sleep", form: "napping", timer: "take_cover")
    body = response.body
    expect(body).to include("Measured from", "Before or after", "Repeat every", "Only when")
    expect(body).to include("data-ench-duration", "data-ench-seconds=\"300\"", "familiar-arg-read")
    expect(body).not_to include("placeholder=\"name\"", "placeholder=\"none\"")
    expect(body).not_to include("placeholder=\"once\"")
  end

  it "pastes Copy as Arcana back in as an archetype, replacing one of the same name" do
    text = Archetypes::CopyText.new(pet).text
    pet.update!(definition: pet.definition.merge("signs" => []))
    post paste_arcana_archetypes_path, params: { text: text }
    expect(response).to redirect_to(arcana_archetype_path(pet))
    expect(pet.reload.definition["signs"].pluck("name")).to eq(["asleep"])

    post paste_arcana_archetypes_path, params: { text: "x = Universal.print(\"hi\")::String" }
    expect(flash[:alert]).to include("Archetype.define")
  end

  it "keeps Delete in the header, out of the page's work, and still deletes" do
    get arcana_archetype_path(pet)
    header = response.body[%r{<header class="ench-header">.*?</header>}m]
    expect(header).to include("aria-label=\"Delete Pet\"")
    expect(response.body.sub(header, "")).not_to include("Delete Pet")

    delete arcana_archetype_path(pet)
    expect(Archetype.exists?(pet.id)).to be(false)
  end

  it "opens a new spell with an attunement filled in" do
    get new_arcana_spell_path(attunement: "enchantment::Whisper on::napping")
    expect(response.body).to include("value=\"enchantment::Whisper on::napping\"")
  end
end
