require "rails_helper"

RSpec.describe "Jil classes", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [{ name: "nap_length", type: "duration", default: "2h" }],
        machines: [
          { name: "sleep", states: ["awake", "napping", "overnight"] },
          { name: "place", states: ["home", "gone"] },
        ],
        events:   [
          {
            name:   "nap_toggle",
            routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          {
            name:   "leave",
            routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }],
          },
        ],
        checks:   [
          { name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] },
        ],
        timers:   [
          { name: "wake", while: "napping", at: { amount: "nap_length" } },
          { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
        ],
      },
    )
  }
  let!(:whisper) {
    StateMachines::Engine.create!(user, pet, "Whisper", states: { sleep: "napping" })
  }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  def patch_definition(definition, klass: pet, **extra)
    patch jil_class_path(klass), params: { definition: definition, **extra }.to_json, headers: {
      "Content-Type" => "application/json",
      "Accept"       => "application/json",
    }
  end

  it "lists classes with their instances' states" do
    get jil_classes_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Pet", "Whisper", "napping")
  end

  it "renders the class page with the editor's methods grouped by where they come from" do
    get jil_class_path(pet)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("In the Jil editor", "From the machine", "sleep_state")
    expect(response.body).to include("nap_toggle!")
    expect(response.body).to include("Copy as Jil", "Class.define(&quot;Pet&quot;")
  end

  it "draws a machine with the instance's state and the tasks listening on it as Jil blocks" do
    task = create(
      :task,
      user:     user,
      name:     "Whisper Napped",
      listener: "state-machine::Whisper on::napping",
      code:     "said = Global.print(\"Asleep\")::String",
    )
    get machine_jil_class_path(pet, machine: "sleep", state: "napping")
    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include("sm-node-current", "Whisper Napped")
    expect(body).to include("state-machine::Whisper on::napping")
    expect(body).to include("Global", "Asleep", jil_task_path(task))
    expect(body).to include(new_jil_task_path(listener: "state-machine::Whisper off::napping"))
    expect(body).to include("state-machine::Whisper timer::take_cover", "check · asleep")
  end

  it "saves a changed definition and answers with it normalized" do
    definition = pet.definition.deep_dup
    definition["events"][0]["cooldown"] = 90
    definition["timers"][0]["every"] = "nap_length"
    patch_definition(definition)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("definition", "events", 0, "cooldown")).to eq(90)
    expect(pet.reload.spec.event("nap_toggle")["cooldown"]).to eq(90)
    expect(pet.spec.timer("wake")["every"]).to eq("nap_length")
  end

  it "refuses a definition that doesn't hold together and keeps the saved one" do
    definition = pet.definition.deep_dup
    definition["events"][0]["routes"][0]["to"] = "nowhere"
    patch_definition(definition)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["errors"]).to include(a_string_including("nowhere"))
    expect(pet.reload.spec.event("nap_toggle")["routes"].pluck("to")).to eq(["napping", "awake"])
  end

  it "follows a renamed state everywhere the definition reads it" do
    definition = pet.definition.deep_dup
    definition["machines"][0]["states"][1]["name"] = "dozing"
    patch_definition(definition, rename: { kind: :state, from: "napping", to: "dozing" })
    expect(response).to have_http_status(:ok)
    spec = pet.reload.spec
    expect(spec.timer("wake")["while"]).to eq("dozing")
    expect(spec.check("asleep")["parts"].pluck("is")).to eq(["dozing", "overnight"])
    expect(spec.event("leave")["routes"].pluck("from")).to eq(["home", "dozing"])
  end

  it "carries a rename into an instance's own checks and timers" do
    whisper.update!(
      definition: {
        checks: [{ name: "dozing", parts: [{ is: "napping" }] }],
        timers: [{ name: "nudge", while: "napping", at: { amount: "1h" } }],
      },
    )
    definition = pet.definition.deep_dup
    definition["machines"][0]["states"][1]["name"] = "dozing_off"
    patch_definition(definition, rename: { kind: :state, from: "napping", to: "dozing_off" })
    expect(response).to have_http_status(:ok)
    own = whisper.reload.definition
    expect(own.dig("checks", 0, "parts", 0, "is")).to eq("dozing_off")
    expect(own.dig("timers", 0, "while")).to eq("dozing_off")
  end

  it "refuses a change that would strand an instance's own check, naming the instance" do
    whisper.update!(definition: { checks: [{ name: "dozing", parts: [{ is: "overnight" }] }] })
    definition = pet.definition.deep_dup
    definition["machines"][0]["states"].pop
    definition["checks"][0]["parts"].pop
    patch_definition(definition)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["errors"]).to include(a_string_including("Whisper:", "overnight"))
    expect(pet.reload.spec.state_names).to include("overnight")
  end

  it "refuses a class name Jil already reads as one of its own" do
    post jil_classes_path, params: { name: "ContactData", kind: "standard" }
    expect(response).to redirect_to(jil_classes_path)
    expect(flash[:alert]).to include("already a Jil class")
    expect(user.jil_classes.find_by(name: "ContactData")).to be_nil
  end

  it "removes what only made sense with a removed state" do
    patch_definition(pet.definition, prune: { kind: :state, name: "napping" })
    expect(response).to have_http_status(:ok)
    spec = pet.reload.spec
    expect(spec.state_names).not_to include("napping")
    expect(spec.timers).to be_empty
    expect(spec.event("nap_toggle")).to be_nil
    expect(spec.check("asleep")["parts"].pluck("is")).to eq(["overnight"])
  end

  it "opens an empty class and takes its first machine" do
    post jil_classes_path, params: { name: "Box", kind: "standard" }
    box = user.jil_classes.find_by(name: "Box")
    expect(response).to redirect_to(jil_class_path(box))
    get jil_class_path(box)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("+ Machine", "First state")

    patch_definition({ machines: [{ name: "lid", states: [{ name: "shut" }] }] }, klass: box)
    expect(response).to have_http_status(:ok)
    expect(box.reload.spec.state_names).to eq(["shut"])
  end

  it "draws a class of only a value and a method as complete, its method in the editor list" do
    create(:task, user: user, name: "Greet", listener: "function(String:Who)::String", code: "")
    host = user.jil_classes.create!(
      name:       "Host",
      definition: {
        values:  [{ name: "greeting", type: "string", default: "Hi" }],
        methods: [{ name: "greet", task: "Greet", on: "instance" }],
      },
    )
    get jil_class_path(host)
    expect(response).to have_http_status(:ok)
    body = response.body
    editor = body[/In the Jil editor.*?<\/section>/m]
    expect(editor).to include("From methods", "greet", "Who")
    expect(body.index(">Methods<")).to be < body.index(">Machines<")
    expect(body).not_to include(">Checks<", "Events across machines")
  end

  it "opens a machine with no states yet and takes its first one" do
    post jil_classes_path, params: { name: "Gate", kind: "machine" }
    gate = user.jil_classes.find_by(name: "Gate")
    expect(response).to redirect_to(machine_jil_class_path(gate, machine: "state"))
    get machine_jil_class_path(gate, machine: "state")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("+ State")
    expect(response.body).not_to include("sm-diagram-wrap")

    patch_definition({ machines: [{ name: "state", states: [{ name: "closed" }] }] }, klass: gate)
    expect(response).to have_http_status(:ok)
    get machine_jil_class_path(gate, machine: "state")
    expect(response.body).to include("sm-diagram-wrap", "closed")
  end

  it "labels every field and gives durations the shared box" do
    get machine_jil_class_path(pet, machine: "sleep", state: "napping", timer: "take_cover")
    body = response.body
    expect(body).to include("Measured from", "Before or after", "Repeat every", "Only when")
    expect(body).to include("data-sm-duration", "data-sm-seconds=\"300\"", "byte-arg-read")
    expect(body).not_to include("placeholder=\"name\"", "placeholder=\"none\"")
    expect(body).not_to include("placeholder=\"once\"")
  end

  it "pastes Copy as Jil back in as a class, replacing one of the same name" do
    text = JilClasses::CopyText.new(pet).text
    pet.update!(definition: pet.definition.merge("checks" => []))
    post paste_jil_classes_path, params: { text: text }
    expect(response).to redirect_to(jil_class_path(pet))
    expect(pet.reload.definition["checks"].pluck("name")).to eq(["asleep"])

    post paste_jil_classes_path, params: { text: "x = Global.print(\"hi\")::String" }
    expect(flash[:alert]).to include("Class.define")
  end

  it "keeps Delete in the header, out of the page's work, and still deletes" do
    get jil_class_path(pet)
    header = response.body[%r{<header class="sm-header">.*?</header>}m]
    expect(header).to include("aria-label=\"Delete Pet\"")
    expect(response.body.sub(header, "")).not_to include("Delete Pet")

    delete jil_class_path(pet)
    expect(JilClass.exists?(pet.id)).to be(false)
  end

  it "opens a new task with a listener filled in" do
    get new_jil_task_path(listener: "state-machine::Whisper on::napping")
    expect(response.body).to include("value=\"state-machine::Whisper on::napping\"")
  end
end
