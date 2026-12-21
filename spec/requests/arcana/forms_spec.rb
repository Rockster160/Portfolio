require "rails_helper"

RSpec.describe "Arcana forms", type: :request do
  let(:owner) { create(:user) }
  let(:chelsea) { create(:user) }
  let(:stranger) { create(:user) }
  let!(:owner_convo) { owner.conversations.create!(mode: :familiar, name: "Byte") }
  let!(:yoga) { create(:box, user: owner, name: "Yoga Room", created_at: 2.days.ago) }
  let!(:photo) { create(:box, user: owner, name: "Photography", parent_key: yoga.param_key, created_at: 1.day.ago) }
  let!(:hers) { create(:box, user: chelsea, name: "Sewing Room") }

  # A form like the one for filing a new box: where it goes (starting in the
  # container filed into last), its name, what kind of box it is, and whether
  # to send its label to the owner.
  let(:code) {
    <<~'ARCANA'
      input = Universal.input_data()::Hash
      response = input.get("response")::Hash
      answered = response.presence()::Boolean
      done = Universal.if({
        c1 = Universal.ref(answered)::Boolean
      }, {
        where = response.get("Location")::Hash
        where_id = where.get("id")::String
        inside = Box.find(where_id)::Box
        name = response.get("Box name")::String
        picked = response.get("Container")::String
        custom = response.get("Custom container")::String
        has_custom = custom.presence()::Boolean
        notes = Universal.ternary(has_custom, custom, picked)::String
        made = Box.create(name, inside, notes, "")::Box
        handle = made.id()::String
        to_print = response.get("Send to Rocco to print")::Boolean
        p1 = Universal.if({
          p2 = Universal.ref(to_print)::Boolean
        }, {
          p3 = Familiar.label("box", handle, "", "")::Boolean
        }, {})::Any
        result = Hash.new({
          r1 = Keyval.new("title", "Added #{name}")::Keyval
        })::Hash
        r2 = Universal.return(result)::Hash
      }, {})::Any
      newest = Box.newest()::Box
      parent = newest.parent()::Box
      up_top = newest.topLevel()::Boolean
      start = Universal.ternary(up_top, newest, parent)::Box
      locQ = SummonsQuestion.search("Location", "boxes:", "", "", false, false, start)::SummonsQuestion
      nameQ = SummonsQuestion.text("Box name", "")::SummonsQuestion
      noColors = Hash.new({})::Hash
      kindQ = SummonsQuestion.chips("Container", {
        k1 = String.new("Small Cosco Bin")::String
        k2 = String.new("Small Clear Container")::String
      }, "", noColors, true)::SummonsQuestion
      customQ = SummonsQuestion.text("Custom container", "")::SummonsQuestion
      printQ = SummonsQuestion.checkbox("Send to Rocco to print", false)::SummonsQuestion
      opts = Array.new({
        o1 = Universal.ref(locQ)::Hash
        o2 = Universal.ref(nameQ)::Hash
        o3 = Universal.ref(kindQ)::Hash
        o4 = Universal.ref(customQ)::Hash
        o5 = Universal.ref(printQ)::Hash
      })::Array
      form = Hash.new({
        f1 = Keyval.new("title", "Add Box")::Keyval
      })::Hash
      f2 = form.set!("options", opts)::Hash
      f3 = Universal.return(form)::Hash
    ARCANA
  }
  let!(:spell) { create(:spell, user: owner, name: "Add Box", attunement: "", code: code) }

  before { SharedSpell.create!(spell: spell, user: chelsea) }

  def submit(answers)
    post arcana_form_path(spell), params: { response: answers }
  end

  def label_cards = owner_convo.messages.reload.select { |message| LabelPrinter::Card.card?(message) }

  it "is valid Arcana" do
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  describe "opening a shared form" do
    it "asks someone it's shared with, starting where the owner last filed" do
      sign_in(chelsea)
      get arcana_form_path(spell)

      expect(response).to have_http_status(:ok)
      field = Nokogiri::HTML(response.body).at_css(".summons-search-field")
      expect(JSON.parse(field["data-value"])).to include("id" => yoga.param_key, "title" => "Yoga Room")
      # Her box search looks through the owner's boxes, signed for this one search.
      token = JSON.parse(field["data-config"])["as"]
      expect(SummonsSearch.signed_user(token, "boxes:")).to eq(owner)
      expect(response.body).to include("Small Cosco Bin", "Send to Rocco to print")
    end

    it "starts on the newest box itself when that went in at the top level" do
      garage = create(:box, user: owner, name: "Garage")
      sign_in(chelsea)
      get arcana_form_path(spell)

      field = Nokogiri::HTML(response.body).at_css(".summons-search-field")
      expect(JSON.parse(field["data-value"])).to include("id" => garage.param_key)
    end

    it "lets an optional row of chips go unpicked" do
      sign_in(chelsea)
      get arcana_form_path(spell)

      chips = Nokogiri::HTML(response.body).at_css(".summons-chips")
      expect(chips["class"]).to include("optional")
      expect(chips.css("input[type=radio][required]")).to be_empty
    end

    it "is not there for anyone it isn't shared with" do
      sign_in(stranger)
      get arcana_form_path(spell)

      expect(response).to have_http_status(:redirect)
      expect(response.body).not_to include("Add Box")
    end
  end

  describe "answering a shared form" do
    it "files the box in the owner's inventory and sends its label to the owner" do
      sign_in(chelsea)
      submit(
        "Location"               => { "id" => photo.param_key, "title" => "Photography" },
        "Box name"               => "Lenses",
        "Container"              => "Small Cosco Bin",
        "Custom container"       => "",
        "Send to Rocco to print" => "true",
      )

      made = owner.boxes.find_by!(name: "Lenses")
      expect(made.parent_key).to eq(photo.param_key)
      expect(made.notes).to eq("Small Cosco Bin")
      expect(chelsea.boxes.where(name: "Lenses")).to be_empty
      expect(LabelPrinter::Card.label(label_cards.sole)).to include(id: made.param_key, title: "Lenses")
      expect(response.body).to include("Added Lenses")
    end

    it "takes a custom container over a picked one, and sends no label unasked" do
      sign_in(chelsea)
      submit(
        "Location"               => { "id" => yoga.param_key, "title" => "Yoga Room" },
        "Box name"               => "Mats",
        "Container"              => "Small Cosco Bin",
        "Custom container"       => "Laundry basket",
        "Send to Rocco to print" => "false",
      )

      expect(owner.boxes.find_by!(name: "Mats").notes).to eq("Laundry basket")
      expect(label_cards).to be_empty
    end

    it "files with no container when none was picked" do
      sign_in(chelsea)
      submit(
        "Location"               => { "id" => yoga.param_key, "title" => "Yoga Room" },
        "Box name"               => "Blocks",
        "Container"              => "",
        "Custom container"       => "",
        "Send to Rocco to print" => "false",
      )

      expect(owner.boxes.find_by!(name: "Blocks").notes).to be_nil
    end

    it "can't file into someone else's box" do
      sign_in(chelsea)
      submit(
        "Location"               => { "id" => hers.param_key, "title" => "Sewing Room" },
        "Box name"               => "Thread",
        "Container"              => "",
        "Custom container"       => "",
        "Send to Rocco to print" => "false",
      )

      expect(owner.boxes.find_by!(name: "Thread").parent_key).to be_nil
      expect(hers.reload.boxes).to be_empty
    end
  end
end
