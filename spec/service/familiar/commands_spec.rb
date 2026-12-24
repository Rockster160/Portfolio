require "rails_helper"

# A Spell leaves a key with `Familiar.command("Hall Button")`, Familiar fills it
# from "set the hall button to ...", and the next cast of the spell runs the
# items saved there: talent calls straight away, `ask_familiar` handed back to Familiar.
RSpec.describe Familiar::Commands do
  let(:user) { create(:user) }
  let(:ctx)    { Familiar::TalentContext.new(user) }
  let(:talent) { Familiar::Talents[:set_command] }

  let!(:button) {
    Spell.create!(
      user: user, name: "Hall Button", attunement: "hall-button", enabled: true,
      code: %(cmd = Familiar.command("Hall Button")::Boolean)
    )
  }
  let!(:chill) {
    Spell.create!(user: user, name: "Chill Mode", attunement: "chill-mode", enabled: true, familiar_enabled: true, code: "")
  }

  let(:chill_item) { { talent_name: :cast_spell, payload: { name: "Chill Mode" } } }
  let(:ask_item)   { { talent_name: :ask_familiar, payload: { text: "close whichever garage door is open" } } }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
  }

  def set!(key, items)
    payload = { key: key, items: JSON.generate(items) }
    talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
  end

  describe "the keys" do
    it "are read off the spells that call Familiar.command, once each" do
      Spell.create!(
        user: user, name: "Printer Panel", attunement: "printer-panel", enabled: true,
        code: %(a = Familiar.command("Printer Top")::Boolean\nb = Familiar.command("hall button")::Boolean)
      )

      expect(described_class.keys(user)).to eq(["Hall Button", "Printer Top"])
    end

    it "leave out a spell that's switched off" do
      button.update!(enabled: false)

      expect(described_class.keys(user)).to be_empty
    end

    it "match loosely, but only the words of a real key", :aggregate_failures do
      expect(described_class.key(user, "button hall")).to eq("Hall Button")
      expect(described_class.key(user, "porch button")).to be_nil
    end

    it "are found by the button that runs them, when the key has a name of its own", :aggregate_failures do
      Spell.create!(
        user: user, name: "Button", attunement: %(hass-button:device_name::"Btn#4"), enabled: true,
        code: %(ran = Familiar.command("Button")::Boolean)
      )
      described_class.save!(user, "Button", [chill_item])

      expect(described_class.key(user, "btn 4")).to eq("Button")
      set!("btn 4", [])
      expect(described_class.items(user, "Button")).to be_empty
    end

    it "are named with what runs them when the one asked for isn't there" do
      Spell.create!(
        user: user, name: "Button", attunement: %(hass-button:device_name::"Btn#4"), enabled: true,
        code: %(ran = Familiar.command("Button")::Boolean)
      )

      expect { set!("porch light", []) }.to raise_error(/Button \(pressing Btn#4\) and Hall Button/)
    end

    it "are listed for the model with what each does now" do
      set!("hall button", [chill_item, ask_item])

      expect(described_class.roster(user)).to eq([
        "Hall Button (cast spell: Chill Mode, ask Familiar: \"close whichever garage door is open\")",
      ])
    end
  end

  describe "running a spell while a button is being programmed" do
    let(:cast) { Familiar::Talents[:cast_spell] }

    def guard(said)
      cast[:guard].call({}, Familiar::TalentContext.new(user, said: said))
    end

    it "is refused, since the button runs it when pressed", :aggregate_failures do
      expect { guard("btn 7 should flash my desk light blue") }.to raise_error(/press it to try it/)
      expect { guard("Program button 9 to flash the desk light blue") }.to raise_error(/set_command/)
      expect { guard("when I hold the hall button, turn on chill mode") }.to raise_error(/set_command/)
    end

    it "goes ahead when they want it to happen now", :aggregate_failures do
      expect { guard("flash my desk light blue") }.not_to raise_error
      expect { guard("turn on chill mode") }.not_to raise_error
      expect { guard(nil) }.not_to raise_error
    end
  end

  describe "set_command" do
    it "saves the items in the crystal under the key's own spelling" do
      set!("hall button", [chill_item, ask_item])

      expect(described_class.items(user, "Hall Button")).to eq([
        { "talent_name" => "cast_spell", "payload" => { "name" => "Chill Mode" } },
        { "talent_name" => "ask_familiar", "payload" => { "text" => "close whichever garage door is open" } },
      ])
    end

    it "replaces what was there, and an empty list clears it", :aggregate_failures do
      set!("Hall Button", [chill_item])
      set!("Hall Button", [ask_item])
      expect(described_class.items(user, "Hall Button").pluck("talent_name")).to eq(["ask_familiar"])

      set!("Hall Button", [])
      expect(described_class.items(user, "Hall Button")).to be_empty
      expect(button.reload.archived_at).to be_nil
    end

    it "adds to what's there when asked to, leaving the saved arguments as they were" do
      tree = { talent_name: :cast_sigil, payload: { name: "Chill Mode", Target: "christmas_tree" } }
      allow(Familiar::Rituals).to receive(:sanitize) { |rows, _ctx| rows }
      set!("Hall Button", [tree])

      payload = { key: "Hall Button", items: JSON.generate([ask_item]), add: true }
      talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)

      expect(described_class.items(user, "Hall Button")).to eq([
        { "talent_name" => "cast_sigil", "payload" => { "name" => "Chill Mode", "Target" => "christmas_tree" } },
        { "talent_name" => "ask_familiar", "payload" => { "text" => "close whichever garage door is open" } },
      ])
    end

    it "shows every argument a saved item carries, so a replace can keep it whole" do
      described_class.save!(user, "Hall Button", [
        { "talent_name" => "cast_sigil", "payload" => { "name" => "HASS Switch", "Action" => "toggle", "Target" => "christmas_tree" } },
      ])

      expect(described_class.roster(user)).to eq([
        "Hall Button (cast sigil: HASS Switch (Action: toggle, Target: christmas_tree))",
      ])
    end

    it "refuses a key no spell calls, naming the ones that exist" do
      expect {
        talent[:confirm].call({ key: "Porch Button", items: "[]" }, ctx)
      }.to raise_error(/the ones their automations have are Hall Button/)
    end

    it "refuses a talent call that names nothing real" do
      bad = JSON.generate([{ talent_name: :cast_spell, payload: { name: "Porch Lights" } }])

      expect { talent[:confirm].call({ key: "Hall Button", items: bad }, ctx) }.to raise_error(/Porch Lights/)
    end

    describe "asked to make a hold do something" do
      def guard!(items, said:, add: false)
        hold_ctx = Familiar::TalentContext.new(user, said: said)
        payload = { key: "Hall Button", items: JSON.generate(items), add: add }
        resolved = payload.merge(talent[:confirm].call(payload, hold_ctx)[:resolved])
        talent[:guard].call(resolved, hold_ctx)
      end

      let(:asked) { "Does holding the hall button close the garage? If not, can you make it so?" }

      before { set!("Hall Button", [chill_item]) }

      it "refuses the new call saved alone, naming what the tap does now" do
        expect {
          guard!([ask_item], said: asked)
        }.to raise_error(/Hall Button now does cast spell: Chill Mode.*would drop that/)
      end

      it "refuses the new call added ungated, which every tap would also run" do
        expect {
          guard!([ask_item], said: asked, add: true)
        }.to raise_error(/run the new call on every press/)
      end

      it "refuses a hold that leaves out what the tap does" do
        expect {
          guard!([ask_item.merge(only_if: [{ press: "hold" }])], said: asked)
        }.to raise_error(/would drop that/)
      end

      it "lets both through, each gated to its own press" do
        both = [
          chill_item.merge(only_if: [{ press: "single" }]),
          ask_item.merge(only_if: [{ press: "hold" }]),
        ]

        expect { guard!(both, said: asked) }.not_to raise_error
      end

      it "lets a replace through when holding never came up, or the tap is meant to stop" do
        expect { guard!([ask_item], said: "set the hall button to close the garage") }.not_to raise_error
        expect { guard!([ask_item], said: "make holding it close the garage instead") }.not_to raise_error
      end
    end

    it "refuses an ask_familiar with nothing to ask" do
      empty = JSON.generate([{ talent_name: :ask_familiar, payload: {} }])

      expect { talent[:confirm].call({ key: "Hall Button", items: empty }, ctx) }.to raise_error(/needs its `text`/)
    end
  end

  describe "programming a button or phrase that has no key yet" do
    before {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: 1 })
      user.crystals.dig_set(:hass, "Remote", { state: "hold-3", at: 1 })
      user.crystals.dig_set(:hass, "Porch Light", { state: "on", at: 1 })
    }

    def program!(key, items, **trigger)
      payload = { key: key, items: JSON.generate(items), **trigger }
      talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
    end

    it "knows the buttons by the presses they've reported, and lists the ones with nothing on them" do
      expect(described_class.buttons(user)).to eq(["Btn#9", "Remote"])
      expect(described_class.button(user, "button 9")).to eq("Btn#9")
      expect(described_class.roster(user)).to include("button Btn#9 (nothing on it yet)")
    end

    it "names the press that runs the key in its summary, new key or existing", :aggregate_failures do
      fresh = talent[:confirm].call({ key: "Button", items: JSON.generate([chill_item]), button: "button 9" }, ctx)
      expect(fresh[:summary]).to eq("Set **Button** (pressing Btn#9)?")

      program!("Button", [chill_item], button: "button 9")
      again = talent[:confirm].call({ key: "Button", items: JSON.generate([chill_item]) }, ctx)
      expect(again[:summary]).to eq("Set **Button** (pressing Btn#9)?")
    end

    it "makes a spell that runs the key on that button's press, and fills it", :aggregate_failures do
      program!("Button 9", [chill_item], button: "button 9")

      spell = user.spells.find_by!(name: "Button 9")
      expect(spell.attunement).to eq(%(hass-button:device_name::"Btn#9"))
      expect { Arcana::Validator.validate!(spell.code) }.not_to raise_error
      expect(described_class.items(user, "Button 9").pluck("talent_name")).to eq(["cast_spell"])
      expect(described_class.roster(user)).to include("Button 9 (pressing Btn#9: cast spell: Chill Mode)")
      expect(described_class.roster(user)).not_to include("button Btn#9 (nothing on it yet)")

      fires = ->(data) { Arcana::AttunementMatch.call(spell.attunement, :"hass-button", data) }
      expect(fires.call({ device_name: "Btn#9", type: "single" })).to be(true)
      expect(fires.call({ device_name: "Btn#4", type: "single" })).to be(false)
    end

    it "fills the same key when the button is programmed again, whatever it's called" do
      program!("Button 9", [chill_item], button: "Btn#9")
      program!("Christmas tree button", [ask_item], button: "button 9")

      expect(user.spells.where("code LIKE ?", "%Familiar.command(%").count).to eq(2)
      expect(described_class.items(user, "Button 9").pluck("talent_name")).to eq(["ask_familiar"])
    end

    it "still knows a button programmed under its own name", :aggregate_failures do
      program!("Btn#9", [chill_item], button: "Btn#9")
      program!("Btn#9", [ask_item], button: "Btn#9")

      expect(described_class.button(user, "button 9")).to eq("Btn#9")
      expect(user.spells.where(name: "Btn#9").count).to eq(1)
      expect(described_class.items(user, "Btn#9").pluck("talent_name")).to eq(["ask_familiar"])
    end

    it "listens for one kind of press when it's given" do
      program!("Remote hold", [chill_item], button: "remote", press: "hold")

      spell = user.spells.find_by!(name: "Remote hold")
      expect(Arcana::AttunementMatch.call(spell.attunement, :"hass-button", { device_name: "Remote", type: "hold" })).to be(true)
      expect(Arcana::AttunementMatch.call(spell.attunement, :"hass-button", { device_name: "Remote", type: "single" })).to be(false)
    end

    it "listens for a phrase said to Incantation" do
      program!("Movie time", [chill_item], phrase: "Movie time!")

      spell = user.spells.find_by!(name: "Movie time")
      expect(Arcana::AttunementMatch.call(spell.attunement, :incant, { words: "movie time", full: "movie time" })).to be(true)
      expect(Arcana::AttunementMatch.call(spell.attunement, :incant, { words: "no movie time", full: "no movie time" })).to be(false)
      expect(described_class.roster(user)).to include(%(Movie time (saying "movie time": cast spell: Chill Mode)))
    end

    it "refuses a button that has never been pressed, naming the ones that have" do
      expect {
        talent[:confirm].call({ key: "Button 12", items: "[]", button: "button 12" }, ctx)
      }.to raise_error(/no button called "button 12".*Btn#9 and Remote/)
      expect(user.spells.where(name: "Button 12")).to be_empty
    end

    it "removes the spell it made when the key is cleared", :aggregate_failures do
      program!("Button 9", [chill_item], button: "button 9")
      program!("Button 9", [], button: "button 9")

      expect(user.spells.active.where(name: "Button 9")).to be_empty
      expect(described_class.roster(user)).to include("button Btn#9 (nothing on it yet)")

      program!("Christmas tree button", [ask_item], button: "button 9")
      again = user.spells.active.find_by!(name: "Christmas tree button")
      expect(again.attunement).to eq(%(hass-button:device_name::"Btn#9"))
    end

    it "stops a cleared phrase from matching at all" do
      program!("Movie time", [chill_item], phrase: "movie time")
      program!("movie time", [])

      expect(user.spells.active.where(name: "Movie time")).to be_empty
    end

    it "leaves a spell alone when it does more than run the key" do
      program!("Button 9", [chill_item], button: "button 9")
      spell = user.spells.find_by!(name: "Button 9")
      spell.update!(code: "#{spell.code}\nUniversal.counterspell()::Any")
      program!("Button 9", [])

      expect(spell.reload.archived_at).to be_nil
    end

    it "refuses to make a spell just to clear it" do
      expect {
        talent[:confirm].call({ key: "Button 9", items: "[]", button: "button 9" }, ctx)
      }.to raise_error(/pressing Btn#9 has nothing on it to clear/)
      expect(user.spells.where(name: "Button 9")).to be_empty
    end

    it "refuses a new key named the same as one that runs from something else" do
      expect {
        talent[:confirm].call({ key: "hall button", items: "[]", button: "button 9" }, ctx)
      }.to raise_error(/already runs from something else/)
    end
  end

  describe "a button's press flash" do
    let(:flash_url) { "http://10.0.0.5:8123/api/services/script/press_flash_set?return_response" }
    let(:sent) { [] }
    let(:reply) { { ok: true } }

    before {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: 1 })
      user.crystals.set(:local_ip, "10.0.0.5")
      user.crystals.set(:envs, { hass: { auth: "token" } })
      stub_request(:post, flash_url).to_return { |request|
        sent << JSON.parse(request.body)
        { status: 200, body: { changed_states: [], service_response: reply }.to_json }
      }
    }

    def program!(key, items, **rest)
      payload = { key: key, items: items && JSON.generate(items), **rest }.compact
      resolved = talent[:confirm].call(payload, ctx)
      merged = payload.merge(resolved[:resolved])
      talent[:guard].call(merged, ctx)
      result = talent[:execute].call(merged, ctx)
      [talent[:label].call(merged, ctx), talent[:receipt].call(result, ctx), result]
    end

    it "leaves it alone when nothing asks about it" do
      program!("Button 9", [chill_item], button: "button 9")

      expect(a_request(:post, flash_url)).not_to have_been_made
    end

    it "turns it off when what the button does flashes a light of its own", :aggregate_failures do
      Spell.create!(
        user: user, name: "Flash Notification Light", attunement: "flash-light", enabled: true, familiar_enabled: true,
        code: %(flash = Spellbook.HASSPOST("light.desk_notification_light", "light/turn_on", {})::Any)
      )
      blue = { talent_name: :cast_spell, payload: { name: "Flash Notification Light" } }

      label, receipt = program!("Button 9", [blue], button: "button 9")

      expect(sent).to eq([{ "device" => "Btn#9", "enabled" => false }])
      expect(label[:sub]).to include("no press flash")
      expect(receipt).to eq("Set **Button 9**, no press flash ✓")
    end

    it "turns it off for the button while programming it", :aggregate_failures do
      label, receipt = program!("Button 9", [chill_item], button: "button 9", flash: "off")

      expect(sent).to eq([{ "device" => "Btn#9", "enabled" => false }])
      expect(described_class.items(user, "Button 9").pluck("talent_name")).to eq(["cast_spell"])
      expect(label[:sub]).to include("no press flash")
      expect(receipt).to eq("Set **Button 9**, no press flash ✓")
    end

    it "moves it to other lights, switched on", :aggregate_failures do
      program!("Button 9", [chill_item], button: "button 9", flash: "bathroom, light.desk")
      program!("Button 9", [chill_item], flash: "usual")

      expect(sent).to eq([
        { "device" => "Btn#9", "enabled" => true, "flash" => ["bathroom", "light.desk"] },
        { "device" => "Btn#9", "enabled" => true, "flash" => nil },
      ])
    end

    it "changes only the flash when no items are given", :aggregate_failures do
      program!("Button 9", [chill_item], button: "button 9")
      _, receipt = program!("button 9", nil, flash: "off")
      program!("Hold Btn#9", nil, button: "button 9", flash: "usual")

      expect(sent.pluck("device")).to eq(["Btn#9", "Btn#9"])
      expect(described_class.items(user, "Button 9").pluck("talent_name")).to eq(["cast_spell"])
      expect(user.spells.where(name: "Hold Btn#9")).to be_empty
      expect(receipt).to eq("Set **Button 9**, no press flash ✓")
    end

    it "says what a press still runs when only the flash changes" do
      program!("Button 9", [chill_item], button: "button 9")
      _, _, result = program!("button 9", nil, flash: "off")

      expect(result[:press_still_runs]).to contain_exactly(a_string_including("Chill Mode"))
    end

    it "passes on why Home Assistant kept a flash off" do
      reply.merge!(note: "Btn#9 has the no_press_flash label, so it stays off")
      _, receipt = program!("Button 9", nil, button: "button 9", flash: "usual")

      expect(receipt).to end_with("\nBtn#9 has the no_press_flash label, so it stays off")
    end

    it "saves nothing when Home Assistant refuses the lights", :aggregate_failures do
      reply.replace(ok: false, error: "no notification light in kitchen - there are desk and bathroom")

      expect {
        program!("Button 9", [chill_item], button: "button 9", flash: "kitchen")
      }.to raise_error(/kept Btn#9's flash as it was: no notification light in kitchen/)
      expect(user.spells.where(name: "Button 9")).to be_empty
      expect(described_class.items(user, "Button 9")).to be_empty
    end

    it "refuses a flash on a key that isn't a button" do
      expect {
        program!("Hall Button", [chill_item], flash: "off")
      }.to raise_error(/belongs to a button, and Hall Button doesn't run from one/)
    end

    it "needs items unless the flash is changing" do
      expect { program!("Hall Button", nil) }.to raise_error(/items is needed/)
    end
  end

  describe "Familiar.command in Arcana" do
    let(:code) { %(cmd = Familiar.command("Hall Button")::Boolean) }

    def press
      ::Arcana.cast(user, code, {}).ctx.dig(:vars, :cmd, :value)
    end

    it "validates" do
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    it "is false and does nothing when nothing is saved" do
      expect(Arcana).not_to receive(:invoke)

      expect(press).to be(false)
    end

    it "runs saved talent calls straight away, with no model turn", :aggregate_failures do
      set!("Hall Button", [chill_item])
      allow(Arcana).to receive(:invoke).and_call_original
      expect(FamiliarDeliverWorker).not_to receive(:deliver_after_commit)

      expect(press).to be(true)
      expect(Arcana).to have_received(:invoke).with(user, :"chill-mode", {}, auth: :familiar, auth_id: user.id)
    end

    it "hands an ask_familiar item back to Familiar as a request", :aggregate_failures do
      set!("Hall Button", [ask_item])
      allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)

      expect(press).to be(true)
      seed = user.messages.where(direction: :outbound).last
      expect(seed.body).to include(%(Hall Button just ran, and they set it to mean this: "close whichever garage door is open"))
      expect(seed.metadata).to include("kind" => "familiar_invocation", "hidden" => true)
      expect(FamiliarDeliverWorker).to have_received(:deliver_after_commit).with(seed.id)
    end

    # The press is the whole request, so a step that worked leaves nothing in
    # the thread to read.
    it "says nothing in the thread when its steps work", :aggregate_failures do
      set!("Hall Button", [chill_item])

      expect(press).to be(true)
      expect(user.messages.where(direction: :inbound).not_hidden).to be_empty
      expect(user.messages.where("metadata->>'kind' = 'familiar_activity'").count).to eq(1)
    end

    it "shows a step that failed" do
      set!("Hall Button", [chill_item])
      allow(Familiar::Talents).to receive(:dispatch).and_return({ ok: false, error: "the house didn't answer" })

      press

      chips = user.messages.not_hidden.where("metadata->>'kind' = 'familiar_activity'")
      expect(chips.map { |chip| chip.metadata["ok"] }).to eq([false])
    end

    describe "toggling a list item" do
      let(:list) { create(:list, user: user, name: "GO") }
      let!(:section) { Section.create!(list: list, name: "Rocco", color: "#888888") }

      before { set!("Hall Button", [{ talent_name: :toggle_list_item, payload: { list: "GO", item: "Watch Charging" } }]) }

      it "adds it when it's missing and takes it off when it's there, in the section it was in", :aggregate_failures do
        list.list_items.create!(name: "Watch Charging", section: section).soft_destroy
        expect(list.list_items.reload.pluck(:name)).to be_empty

        press
        expect(list.list_items.reload.pluck(:name, :section_id)).to eq([["Watch Charging", section.id]])

        press
        expect(list.list_items.reload.pluck(:name)).to be_empty
        expect(user.messages.where(direction: :inbound).not_hidden).to be_empty
      end
    end

    describe "an item that only runs sometimes" do
      let(:workout) { { find: "action_events", query: 'name:"Workout"' } }

      before {
        set!("Hall Button", [
          chill_item.merge(only_if: [workout.merge(expect: "found")]),
          ask_item.merge(only_if: [workout.merge(expect: "missing")]),
        ])
        allow(Arcana).to receive(:invoke).and_call_original
        allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)
      }

      it "is saved with its condition, and says so" do
        expect(described_class.roster(user).first).to include('only if any action events match `name:"Workout"`')
      end

      it "runs only the items whose conditions hold, with no model turn", :aggregate_failures do
        ActionEvent.create!(user: user, name: "Workout", timestamp: Time.current)

        press

        expect(Arcana).to have_received(:invoke).with(user, :"chill-mode", {}, auth: :familiar, auth_id: user.id)
        expect(FamiliarDeliverWorker).not_to have_received(:deliver_after_commit)
      end

      it "skips the ones that don't" do
        press

        expect(Arcana).not_to have_received(:invoke)
        expect(FamiliarDeliverWorker).to have_received(:deliver_after_commit).once
      end
    end

    describe "a tap doing one thing and a hold another" do
      def press_as(type)
        ::Arcana.cast(user, code, { device_name: "Btn#5", type: type })
      end

      before {
        set!("Hall Button", [
          chill_item.merge(only_if: [{ press: "single" }]),
          ask_item.merge(only_if: [{ press: "hold" }]),
        ])
        allow(Arcana).to receive(:invoke).and_call_original
        allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)
      }

      it "is saved with the press each item waits for" do
        expect(described_class.roster(user).first).to eq(
          "Hall Button (cast spell: Chill Mode only if it's a single press, " \
          "ask Familiar: \"close whichever garage door is open\" only if it's a hold press)",
        )
      end

      it "runs only the hold item on a hold", :aggregate_failures do
        press_as("hold")

        expect(Arcana).not_to have_received(:invoke)
        expect(FamiliarDeliverWorker).to have_received(:deliver_after_commit).once
      end

      it "runs only the tap item on a single press", :aggregate_failures do
        press_as("single")

        expect(Arcana).to have_received(:invoke).with(user, :"chill-mode", {}, auth: :familiar, auth_id: user.id)
        expect(FamiliarDeliverWorker).not_to have_received(:deliver_after_commit)
      end

      it "runs neither when nothing was pressed, and says so", :aggregate_failures do
        press

        expect(Arcana).not_to have_received(:invoke)
        expect(FamiliarDeliverWorker).not_to have_received(:deliver_after_commit)
        chips = user.messages.not_hidden.where("metadata->>'kind' = 'familiar_activity'")
        expect(chips.map { |chip| chip.metadata["ok"] }).to eq([false, false])
      end
    end

    it "refuses a press that isn't single, double or hold" do
      bad = JSON.generate([chill_item.merge(only_if: [{ press: "squeeze" }])])

      expect { talent[:confirm].call({ key: "Hall Button", items: bad }, ctx) }.to raise_error(/single, double or hold/)
    end

    it "skips an item whose condition can't be answered, and says so" do
      described_class.save!(user, "Hall Button", [
        { "talent_name" => "cast_spell", "payload" => { "name" => "Chill Mode" }, "only_if" => { "kind" => "arcana", "spell" => "Gone", "expect" => "truthy" } },
      ])
      expect(Arcana).not_to receive(:invoke)

      press

      chip = user.messages.not_hidden.find_by!("metadata->>'kind' = 'familiar_activity'")
      expect(chip.metadata["ok"]).to be(false)
    end

    it "does not press itself again from inside its own run" do
      button.update!(familiar_enabled: true, code: %(cmd = Familiar.command("Hall Button")::Boolean))
      set!("Hall Button", [{ talent_name: :cast_spell, payload: { name: "Hall Button" } }])
      allow(Arcana).to receive(:invoke).and_call_original

      expect(press).to be(true)
      expect(Arcana).to have_received(:invoke).once
    end
  end
end
