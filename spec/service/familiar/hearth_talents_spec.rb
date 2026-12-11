require "rails_helper"

# A hearth's own chat: the pet on a hearth, set up by talking to it. The hearth
# talents exist only on a hearth's thread, and every change they make unticks
# back off.
RSpec.describe "Familiar hearth talents" do
  let(:user) { create(:user, username: "hearthowner") }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let(:partner) { create(:user, username: "zelie") }
  let(:hearth) {
    user.conversations.create!(
      mode:            :familiar,
      name:            "Kitchen",
      last_message_at: Time.current,
      metadata:        { "hearth" => true, "chore_tags" => ["Kitchen"] },
    )
  }
  let(:chat) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  before {
    user.update!(chore_household_id: household.id)
    partner.update!(chore_household_id: household.id)
    ChoreHouseholdMembership.create!(chore_household: household, user: partner)
  }

  def run(name, payload, conversation: hearth)
    talent = Familiar::Talents[name]
    ctx    = Familiar::TalentContext.new(user, conversation: conversation)
    resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
    outcome = Familiar::Talents.dispatch(talent, resolved, Familiar::TalentContext.new(user, conversation: conversation))
    raise outcome[:error] unless outcome[:ok]

    outcome[:data]
  end

  def dispel
    Dispel.call(user)
  end

  describe "where they're offered" do
    let(:hearth_talents) { %i[pin_chore unpin_chore add_credit_button set_hearth_groups] }

    it "offers them in full on a hearth's own chat and nowhere else" do
      on_hearth = Familiar::TalentIndex.schemas(user: user, conversation: hearth)
      elsewhere = Familiar::TalentIndex.schemas(user: user, conversation: chat)

      hearth_talents.each { |name|
        schema = on_hearth.find { |s| s[:name] == name }
        expect(schema[:parameters][:properties]).to be_present, "#{name} should be offered in full"
      }
      expect(elsewhere.pluck(:name) & hearth_talents).to eq([])
    end

    it "refuses one that arrives off a hearth" do
      talent = Familiar::Talents[:pin_chore]
      call = { name: "pin_chore", arguments: { chore: "Dishes" }.to_json }
      output, = Familiar::Oracle::Turn.resolve_call(talent, call, user: user, conversation: chat)

      expect(output.to_s).to include("only works from a hearth's own chat")
    end
  end

  describe "pin_chore / unpin_chore" do
    let!(:litter) { household.chores.create!(created_by_user: user, name: "Litter box", tags: ["Pets"]) }

    it "pins a chore to the hearth it's said on, and dispels it" do
      run(:pin_chore, { chore: "litter" })

      expect(hearth.reload.pinned_chore_ids).to eq([litter.id])
      dispel
      expect(hearth.reload.pinned_chore_ids).to eq([])
    end

    it "takes a pin off, and refuses one that isn't pinned" do
      hearth.update!(pinned_chore_ids: [litter.id])

      run(:unpin_chore, { chore: "litter" })
      expect(hearth.reload.pinned_chore_ids).to eq([])

      dispel
      expect(hearth.reload.pinned_chore_ids).to eq([litter.id])

      household.chores.create!(created_by_user: user, name: "Dishes")
      expect { run(:unpin_chore, { chore: "dishes" }) }.to raise_error(/isn't pinned here/)
    end

    it "leaves the rest of the hearth's settings alone on a dispel" do
      run(:pin_chore, { chore: "litter" })
      hearth.update!(metadata: hearth.metadata.merge("chore_dreams" => false))

      dispel

      expect(hearth.reload.chore_dreams?).to be(false)
      expect(hearth.chore_tags).to eq(["Kitchen"])
    end
  end

  describe "add_credit_button" do
    let!(:dishes) { household.chores.create!(created_by_user: user, name: "Dishes") }

    it "files a button under the hearth's groups, crediting who they named, and dispels it" do
      result = run(:add_credit_button, { chore: "dishes", credit: "Zelie" })
      button = ChoreCreditButton.find(result[:button_id])

      expect(button.slice(:label, :tags, :credit_user_id, :chore_id))
        .to eq("label" => "Dishes, Zelie", "tags" => ["Kitchen"], "credit_user_id" => partner.id, "chore_id" => dishes.id)

      dispel
      expect(ChoreCreditButton.exists?(button.id)).to be(false)
    end

    it "makes a whoever-did-it button" do
      result = run(:add_credit_button, { chore: "dishes", credit: "whoever", label: "Dishes" })

      expect(ChoreCreditButton.find(result[:button_id]).credit_user_id).to be_nil
    end

    it "refuses somebody who isn't in the house" do
      expect { run(:add_credit_button, { chore: "dishes", credit: "Zelda" }) }.to raise_error(/no household member/)
    end
  end

  describe "set_hearth_groups" do
    it "sets the whole list and puts the old one back on a dispel" do
      run(:set_hearth_groups, { groups: "Kitchen, Pets" })
      expect(hearth.reload.chore_tags).to eq(%w[Kitchen Pets])

      dispel
      expect(hearth.reload.chore_tags).to eq(["Kitchen"])
    end
  end

  describe "chores made from a hearth" do
    it "files a new chore under the hearth's groups unless told otherwise" do
      result = run(:create_chore, { name: "Wipe the counters" })
      expect(Chore.find(result[:chore_id]).tags).to eq(["Kitchen"])

      result = run(:create_chore, { name: "Brush the cat", groups: "Pets" })
      expect(Chore.find(result[:chore_id]).tags).to eq(["Pets"])

      result = run(:create_chore, { name: "Call the bank" }, conversation: chat)
      expect(Chore.find(result[:chore_id]).tags).to eq([])
    end

    it "regroups a chore with edit_chore, and dispels it" do
      chore = household.chores.create!(created_by_user: user, name: "Sweep", tags: ["Hall"])

      run(:edit_chore, { chore: "sweep", groups: "Kitchen, Hall" })
      expect(chore.reload.tags).to eq(%w[Kitchen Hall])

      dispel
      expect(chore.reload.tags).to eq(["Hall"])

      run(:edit_chore, { chore: "sweep", groups: "none" })
      expect(chore.reload.tags).to eq([])
    end
  end

  describe "what the pet is told" do
    it "describes the hearth it's on, only on a hearth" do
      dishes = household.chores.create!(created_by_user: user, name: "Dishes")
      hearth.update!(pinned_chore_ids: [dishes.id])

      prompt = Familiar::Personality.for(user, conversation: hearth)

      expect(prompt).to include("## This hearth", "Kitchen", "Dishes")
      expect(Familiar::Personality.for(user, conversation: chat)).not_to include("## This hearth")
    end
  end
end
