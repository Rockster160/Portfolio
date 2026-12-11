require "rails_helper"

RSpec.describe Familiar::RitualsController, type: :controller do
  # The drawer panel is deliberately read-mostly: steps are talent calls with
  # validated arguments, which get written by talking to the familiar. What lives here is
  # the part conversation is bad at - seeing them all, fixing a name, muting one,
  # throwing one away.
  describe "the controller" do
    let(:user) { User.me }

    before { sign_in user }

    # Every line this pet could have reached for, as one pattern. What a ritual
    # says is the companion's own voice (Familiar::VoiceLines) and there are several
    # of each, so a spec pins the SET rather than a phrasing nobody promised.
    def one_of(kind, theme, **vars)
      Regexp.union(
        Familiar::VoiceLines.lines_for(theme, kind).map { |line| Familiar::VoiceLines.render(line[:say], vars) },
      )
    end

    def ritual!(name, enabled: true)
      Ritual.create!(
        user:    user,
        name:    name,
        enabled: enabled,
        steps:   [Ritual.step(:message_partner, { to: "someone", message: "night" })],
      )
    end

    describe "GET #index" do
      # Disabled ones are included, since turning one back on is the point.
      it "lists their own alphabetically, disabled included, with the steps spelled out" do
        ritual!("Wind Down")
        ritual!("Prep Printer", enabled: false)
        Ritual.create!(
          user:  create(:user),
          name:  "Theirs",
          steps: [Ritual.step(:message_partner, { to: "x", message: "y" })],
        )

        get :index
        body = response.parsed_body

        expect(response).to be_successful
        expect(body["rituals"].pluck("name")).to eq(["Prep Printer", "Wind Down"])
        expect(body["rituals"].pluck("enabled")).to eq([false, true])
        expect(body["rituals"].first["summary"]).to be_present
      end
    end

    describe "PATCH #update" do
      # Steps come from save_ritual, which validates them. Letting the panel post
      # raw steps would be a way around that check.
      it "renames one and turns it off without losing it, ignoring posted steps" do
        ritual = ritual!("Nightly")
        before = ritual.steps

        patch :update, params: { id: ritual.id, ritual: { name: "Bedtime", enabled: false, steps: [] } }

        expect(response).to be_successful
        ritual.reload
        expect(ritual.name).to eq("Bedtime")
        expect(ritual.enabled).to be(false)
        expect(ritual.steps).to eq(before)
      end

      it "can't reach someone else's" do
        theirs = Ritual.create!(
          user:  create(:user),
          name:  "Theirs",
          steps: [Ritual.step(:message_partner, { to: "x", message: "y" })],
        )

        patch :update, params: { id: theirs.id, ritual: { name: "Mine" } }

        expect(response).not_to be_successful
        expect(theirs.reload.name).to eq("Theirs")
      end
    end

    describe "DELETE #destroy" do
      it "removes it" do
        ritual = ritual!("Nightly")

        delete :destroy, params: { id: ritual.id }

        expect(response).to have_http_status(:no_content)
        expect(Ritual.exists?(ritual.id)).to be(false)
      end
    end

    # The Quick grid in the hero. Its order is one fact rather than N independent
    # ones, so the whole thing is sent at once: pinning is that list plus one,
    # unpinning is it minus one, and a drag is the new order.
    describe "POST #reorder" do
      it "pins in the order given, unpins anything left out, and clears on nothing" do
        a = ritual!("Alpha")
        b = ritual!("Beta")

        post :reorder, params: { ids: [b.id, a.id] }
        expect(response).to be_successful
        expect([b.reload.position, a.reload.position]).to eq([0, 1])

        post :reorder, params: { ids: [a.id] }
        expect(a.reload.position).to eq(0)
        expect(b.reload.position).to be_nil

        post :reorder, params: { ids: [] }
        expect(a.reload.position).to be_nil
      end

      it "refuses to pin someone else's" do
        theirs = Ritual.create!(
          user:  create(:user),
          name:  "Theirs",
          steps: [Ritual.step(:message_partner, { to: "x", message: "y" })],
        )

        post :reorder, params: { ids: [theirs.id] }

        expect(theirs.reload.position).to be_nil
      end
    end

    describe "POST #run" do
      let(:partner) { create(:user) }
      let(:household) { user.chore_household || ChoreHousehold.create!(name: "Home", owner_user: user) }
      let!(:convo) {
        user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
      }

      before {
        allow(MonitorChannel).to receive(:broadcast_to)
        allow(WebPushNotifications).to receive(:send_to_familiar)
        ChoreHouseholdMembership.create!(chore_household: household, user: partner, role: :member)
        user.update!(chore_household_id: household.id)
        partner.update!(chore_household_id: household.id)
        partner.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
      }

      def nightly!
        Ritual.create!(
          user:  user,
          name:  "Nightly",
          steps: [Ritual.step(:message_partner, { to: partner.username, message: "night" })],
        )
      end

      # A tapped ritual is already decided, so spending a model round trip on
      # having it re-said costs money and reintroduces the one thing a saved
      # sequence removes - a different answer each time.
      it "runs the steps without a model turn, under a line naming the ritual" do
        ritual = nightly!

        expect(FamiliarDeliverWorker).not_to receive(:perform_async)
        post :run, params: { id: ritual.id, conversation_id: convo.id }

        expect(response).to be_successful
        expect(FamiliarRelay.last.body).to eq("night")
        expect(ritual.reload.run_count).to eq(1)
        expect(convo.messages.pluck(:body)).to include(a_string_including("**Nightly**"))
      end

      # A bare heading over nothing reads as the ritual having worked.
      it "says so on the same message when nothing in it could run" do
        ritual = ritual!("Nightly") # targets a name nobody in the household has

        post :run, params: { id: ritual.id, conversation_id: convo.id }

        expect(convo.messages.last.body).to match(one_of(:ritual_empty, convo.familiar_theme))
      end

      it "refuses one that's turned off" do
        ritual = Ritual.create!(user: user, name: "Nightly", enabled: false, steps: [Ritual.step(:message_partner, { to: partner.username, message: "night" })])

        post :run, params: { id: ritual.id, conversation_id: convo.id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(ritual.reload.run_count).to eq(0)
      end

      it "needs a conversation that's really theirs" do
        ritual = ritual!("Nightly")
        theirs = create(:user).conversations.create!(mode: :familiar, name: "Familiar")

        post :run, params: { id: ritual.id, conversation_id: theirs.id }

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  # Turning an Arcana automation into a one-tap button. An Arcana button IS a ritual
  # with one `invoke_spell` step - same record, same runner, same
  # pin/order/mute/delete, and it lands on the Quick grid and the wall tablet.
  describe "Arcana actions in a step" do
    let(:user) { create(:user, id: 4) } # someone with Familiar access

    before { sign_in user }

    def spell!(name:, attunement: "fan-high", description: "Puts the fan on high", **attrs)
      Spell.create!(
        user: user, name: name, attunement: attunement, description: description,
        code: "", enabled: true, familiar_enabled: true, **attrs
      )
    end

    def actions
      response.parsed_body["actions"]
    end

    describe "GET #arcana_actions" do
      # The client filters on name, description AND scope. An attunement with data
      # filters needs a payload a button can't supply, and a sigil takes typed
      # arguments, so neither is offered; nor is one not opted in to Familiar.
      it "offers only automations that fire by name alone, with their description and scope", :aggregate_failures do
        spell!(name: "Fan High", attunement: "fan-high")
        spell!(name: "Categorize", attunement: "event:add name::Transaction")
        spell!(name: "HASS Light", attunement: 'sigil("Action" TAB ["on" "off"]("on"))::None')
        spell!(name: "Private", familiar_enabled: false)

        get :arcana_actions

        expect(response).to be_successful
        expect(actions.pluck("name")).to eq(["Fan High"])
        expect(actions.first["description"]).to eq("Puts the fan on high")
        expect(actions.first["scope"]).to eq("fan-high")
      end

      it "stops offering one that already has a button" do
        spell = spell!(name: "Fan High")
        post :create, params: { spell_id: spell.id }

        get :arcana_actions

        expect(actions).to be_empty
      end
    end

    describe "POST #create" do
      # Every enabled ritual is already on the Quick grid and the kiosk, so
      # adding one here puts a button on the wall.
      it "saves it as a one-step ritual that casts the spell, straight onto the wall pad" do
        spell = spell!(name: "Fan High")

        post :create, params: { spell_id: spell.id }

        expect(response).to have_http_status(:created)
        ritual = user.rituals.last
        expect(ritual.name).to eq("Fan High")
        expect(ritual.steps.length).to eq(1)
        expect(ritual.steps.first["talent_name"]).to eq("invoke_spell")
        expect(ritual.steps.first.dig("payload", "name")).to eq("Fan High")
        expect(user.rituals.for_quick.map(&:name)).to include("Fan High")
      end

      it "takes a shorter label for the wall when one is given" do
        spell = spell!(name: "Printer - Preheat")

        post :create, params: { spell_id: spell.id, name: "Preheat" }

        expect(user.rituals.last.name).to eq("Preheat")
      end

      it "refuses a second one under the same name" do
        spell = spell!(name: "Fan High")
        post :create, params: { spell_id: spell.id }

        post :create, params: { spell_id: spell.id, name: "fan high" }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(user.rituals.count).to eq(1)
      end

      it "refuses an automation that needs data, or someone else's" do
        needs_data = spell!(name: "Categorize", attunement: "event:add name::Transaction")
        theirs = Spell.create!(
          user: create(:user), name: "Not Yours", attunement: "fan-high", code: "", enabled: true, familiar_enabled: true,
        )

        [needs_data, theirs].each do |spell|
          post :create, params: { spell_id: spell.id }
          expect(response).to have_http_status(:unprocessable_entity)
        end
        expect(user.rituals).to be_empty
      end
    end

    it "refuses anyone who can't open Familiar at all" do
      sign_in create(:user)

      get :arcana_actions

      expect(response).to have_http_status(:forbidden)
    end
  end

  # Rearranging the steps a ritual already has: drop one, drag them into a
  # different order, change how many times one runs.
  #
  # What this endpoint deliberately can't do is compose a step. The client sends
  # back the ORIGINAL index of each step it's keeping, so the worst a bug on that
  # side can do is reorder or lose a step - never invent a broken one, which is
  # the failure that made `update` refuse `steps` in the first place.
  describe "editing steps" do
    let(:user) { User.me }
    let(:household) { user.chore_household || ChoreHousehold.create!(name: "Home", owner_user: user) }

    before {
      sign_in user
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      user.update!(chore_household_id: household.id)
    }

    def ritual!
      Ritual.create!(
        user:  user,
        name:  "water cup #{SecureRandom.hex(3)}",
        steps: [
          Ritual.step(:complete_chore, { chore: "8oz Water", count: 3 }),
          Ritual.step(:set_timer, { seconds: 60, then_continue: true }),
          Ritual.step(:log_event, { name: "Water" }),
        ],
      )
    end

    def talents_of(ritual)
      ritual.reload.steps.pluck("talent_name")
    end

    describe "PATCH #steps" do
      it "drops the ones left out and reorders into the order sent, payloads untouched" do
        r = ritual!
        patch :steps, params: { id: r.id, steps: [{ index: 0 }, { index: 2 }] }
        expect(response).to be_successful
        expect(talents_of(r)).to eq(%w[complete_chore log_event])

        r = ritual!
        patch :steps, params: { id: r.id, steps: [{ index: 2 }, { index: 1 }, { index: 0 }] }
        expect(talents_of(r)).to eq(%w[log_event set_timer complete_chore])
        expect(r.steps.second["payload"]).to eq("seconds" => 60, "then_continue" => true)
      end

      # A count of one drops the key, a count nobody meant to type is capped, and
      # a timer has no repeat semantics, so a count on it is ignored.
      it "changes how many times a countable step runs" do
        [
          [[{ index: 0, count: 5 }, { index: 1 }, { index: 2 }], 5],
          [[{ index: 0, count: 1 }, { index: 1 }, { index: 2 }], nil],
          [[{ index: 0, count: 900 }], Familiar::RitualsController::MAX_STEP_COUNT],
          [[{ index: 1, count: 4 }, { index: 0 }], nil],
        ].each do |steps, count|
          r = ritual!
          patch :steps, params: { id: r.id, steps: steps }

          expect(r.reload.steps.first["payload"]["count"]).to eq(count), steps.to_s
        end
      end

      it "refuses to empty a ritual out" do
        r = ritual!

        patch :steps, params: { id: r.id, steps: [] }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(talents_of(r).length).to eq(3)
      end

      # Reorder and prune, not add. Two of the same index is a dragging glitch.
      it "refuses to duplicate a step" do
        r = ritual!

        patch :steps, params: { id: r.id, steps: [{ index: 0 }, { index: 0 }, { index: 1 }] }

        expect(talents_of(r)).to eq(%w[complete_chore set_timer])
      end

      # The panel and the record can be a moment apart, and a step that's already
      # gone is the outcome either way.
      it "shrugs off an index that isn't there any more" do
        r = ritual!

        patch :steps, params: { id: r.id, steps: [{ index: 0 }, { index: 9 }] }

        expect(response).to be_successful
        expect(talents_of(r)).to eq(%w[complete_chore])
      end

      it "never reaches someone else's ritual" do
        theirs = Ritual.create!(
          user:  create(:user),
          name:  "Theirs",
          steps: [
            Ritual.step(:log_event, { name: "Nope" }),
            Ritual.step(:log_event, { name: "Also nope" }),
          ],
        )

        patch :steps, params: { id: theirs.id, steps: [{ index: 0 }] }

        expect(response).not_to be_successful
        expect(theirs.reload.steps.length).to eq(2)
      end
    end

    describe "what the panel is handed to edit" do
      # The original index is all the client can send back. Countable is read off
      # the talent, so a step with no repeat semantics gets no stepper.
      it "carries each step's original index and whether a count applies" do
        r = ritual!

        get :index
        rows = response.parsed_body["rituals"].find { |x| x["id"] == r.id }["step_rows"]

        expect(rows.pluck("index")).to eq([0, 1, 2])
        expect(rows.pluck("countable")).to eq([true, false, true])
        expect(rows.first["count"]).to eq(3)
      end
    end
  end
end
