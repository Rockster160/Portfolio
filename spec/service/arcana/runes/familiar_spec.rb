require "rails_helper"

RSpec.describe Arcana::Runes::Familiar do
  describe "the method" do
    let(:owner)    { User.me }
    let(:asker)    { FactoryBot.create(:user) }
    let!(:owner_convo) { owner.conversations.create!(mode: :familiar, name: "Byte") }
    let!(:asker_convo) { asker.conversations.create!(mode: :familiar, name: "Suki") }

    # A 1x1 JPEG is the smallest thing that clears the FF D8 check and still
    # decodes, which is all any of this cares about.
    let(:jpeg_b64) {
      Base64.strict_encode64(
        ["ffd8ffe000104a46494600010100000100010000ffdb004300ff" \
         "c00011080001000101011100ffc40014000100000000000000000000000000000000" \
         "09ffc40014100100000000000000000000000000000000ffda000c03010002110311" \
         "003f00bfffd9"].pack("H*"),
      )
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def run(code, auth: nil, auth_id: nil)
      ::Arcana.cast(owner, code, {}, auth: auth, auth_id: auth_id)
    end

    it "validates Familiar.say / Familiar.prompt / Familiar.photo Arcana" do
      code = <<~'ARCANA'
        a1 = Familiar.say("Trash goes out tonight")::Boolean
        a2 = Familiar.prompt("remind them trash night is tonight, keep it light")::Boolean
        img = String.new("abc")::String
        a3 = Familiar.photo(img, "Front door")::Boolean
        a4 = Familiar.checklist("Before Bed", "Still to do:")::Numeric
      ARCANA
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    describe "#checklist" do
      let!(:list) { create(:list, name: "Before Bed", user: owner) }

      it "puts the list up as a box per item and answers with the count" do
        create(:list_item, list: list, name: "Lock the back door")
        create(:list_item, list: list, name: "Start the dishwasher")

        ctx = run(<<~'ARCANA')
          boxes = Familiar.checklist("Before Bed", "Still to do before bed:")::Numeric
        ARCANA

        expect(ctx.ctx[:vars][:boxes][:value]).to eq(2)
        action = ConversationAction.where(user: owner, talent_name: "familiar_proposals").last
        expect(action.buttons.pluck("label")).to match_array(["Lock the back door", "Start the dishwasher"])
        expect(owner_convo.messages.last.body).to eq("Still to do before bed:")
      end

      # Nothing left to do is not a thing to buzz someone about, and the caller
      # is better placed than this is to decide whether it deserves words.
      it "posts nothing and answers 0 on an empty list" do
        expect {
          ctx = run(<<~'ARCANA')
            boxes = Familiar.checklist("Before Bed", "Still to do before bed:")::Numeric
          ARCANA
          expect(ctx.ctx[:vars][:boxes][:value]).to eq(0)
        }.not_to change(Message, :count)
      end

      it "answers 0 for a list that isn't theirs" do
        ctx = run(<<~'ARCANA')
          boxes = Familiar.checklist("Some Other List", "Still to do:")::Numeric
        ARCANA

        expect(ctx.ctx[:vars][:boxes][:value]).to eq(0)
      end
    end

    describe "#say" do
      it "hands CompanionDelivery a verbatim inbound message + push" do
        convo = double("conversation")
        allow(Familiar::CompanionRelay).to receive(:conversation_for).with(owner).and_return(convo)

        expect(Familiar::CompanionDelivery).to receive(:deliver_plain).with(
          user:         owner,
          conversation: convo,
          text:         "Trash goes out tonight",
          files:        [],
          metadata:     { kind: :familiar, source: :arcana },
          push_title:   "Trash goes out tonight",
        )

        ctx = run(<<~'ARCANA')
          out = Familiar.say("Trash goes out tonight")::Boolean
        ARCANA
        expect(ctx.ctx[:vars][:out][:value]).to be(true)
      end

      it "returns false and delivers nothing on a blank message" do
        expect(Familiar::CompanionDelivery).not_to receive(:deliver_plain)

        ctx = run(<<~'ARCANA')
          out = Familiar.say("   ")::Boolean
        ARCANA
        expect(ctx.ctx[:vars][:out][:value]).to be(false)
      end

      it "drops the text into the owner's Familiar thread with no model turn" do
        expect(FamiliarDeliverWorker).not_to receive(:perform_async)

        run(<<~'ARCANA')
          ok = Familiar.say("The bins go out tonight")::Boolean
        ARCANA

        message = owner_convo.messages.last
        expect(message.body).to eq("The bins go out tonight")
        expect(message.direction).to eq("inbound")
        expect(message.metadata).to include("kind" => "familiar", "source" => "arcana")
      end
    end

    describe "#prompt" do
      it "seeds an in-character turn tagged familiar_invocation" do
        convo = double("conversation")
        allow(Familiar::CompanionRelay).to receive(:conversation_for).with(owner).and_return(convo)

        expect(Familiar::CompanionDelivery).to receive(:deliver_prompt).with(
          user:         owner,
          conversation: convo,
          seed:         "let them know the wash is done",
          metadata:     { kind: :familiar_invocation, hidden: true, source: :arcana },
        )

        run(<<~'ARCANA')
          p1 = Familiar.prompt("let them know the wash is done")::Boolean
        ARCANA
      end
    end

    describe "#photo" do
      it "posts the decoded frame as an attachment" do
        run(<<~ARCANA)
          img = String.new("#{jpeg_b64}")::String
          ok = Familiar.photo(img, "Front door")::Boolean
        ARCANA

        message = owner_convo.messages.last
        expect(message.body).to eq("Front door")
        expect(message.files.attachments.size).to eq(1)
        expect(message.files.first.content_type).to eq("image/jpeg")
      end

      it "posts the picture on its own when there's no caption" do
        run(<<~ARCANA)
          img = String.new("#{jpeg_b64}")::String
          ok = Familiar.photo(img, "")::Boolean
        ARCANA

        expect(owner_convo.messages.last.files.attachments.size).to eq(1)
        expect(WebPushNotifications).to have_received(:send_to_familiar).with(
          hash_including(title: "📷 New photo"),
        )
      end

      # HASS answers 200 with an empty body when a camera is dead. Storing that
      # puts a broken image in the thread, which reads as an answer.
      it "returns false and posts nothing when the bytes aren't an image" do
        expect {
          run(<<~'ARCANA')
            img = String.new("bm90LWFuLWltYWdl")::String
            ok = Familiar.photo(img, "Front door")::Boolean
          ARCANA
        }.not_to change(Message, :count)
      end

      it "returns false and posts nothing on an empty frame" do
        expect {
          run(<<~'ARCANA')
            img = String.new("")::String
            ok = Familiar.photo(img, "Front door")::Boolean
          ARCANA
        }.not_to change(Message, :count)
      end
    end

    # The reason this file exists. A spell shared with Chelsea RUNS AS ROCCO — that
    # is how it reaches his HASS credentials — so every delivery in it defaulted
    # to his thread. Her asking for the doorbell put the picture on his phone and
    # left her conversation empty.
    describe "who the message goes to" do
      it "answers the person who asked, not the person who owns the spell" do
        run(<<~ARCANA, auth: :familiar, auth_id: asker.id)
          img = String.new("#{jpeg_b64}")::String
          ok = Familiar.photo(img, "Front door")::Boolean
        ARCANA

        expect(asker_convo.messages.count).to eq(1)
        expect(owner_convo.messages.count).to eq(0)
        expect(asker_convo.messages.last.files.attachments.size).to eq(1)
      end

      it "routes a plain say the same way" do
        run(<<~'ARCANA', auth: :familiar, auth_id: asker.id)
          ok = Familiar.say("Nothing on the driveway")::Boolean
        ARCANA

        expect(asker_convo.messages.last.body).to eq("Nothing on the driveway")
        expect(owner_convo.messages.count).to eq(0)
      end

      # A prophecy, an attunement, an `incant:` — nobody asked, so the owner is the answer.
      it "falls back to the owner when nothing fired it on anyone's behalf" do
        run(<<~'ARCANA', auth: :prophecy)
          ok = Familiar.say("The bins go out tonight")::Boolean
        ARCANA

        expect(owner_convo.messages.last.body).to eq("The bins go out tonight")
        expect(asker_convo.messages.count).to eq(0)
      end

      it "falls back to the owner when the acting user is gone" do
        run(<<~'ARCANA', auth: :familiar, auth_id: 0)
          ok = Familiar.say("The bins go out tonight")::Boolean
        ARCANA

        expect(owner_convo.messages.last.body).to eq("The bins go out tonight")
      end
    end
  end

  # Familiar.sayEvent — the same fixed message as Familiar.say, but addressed to
  # whoever the EVENT belongs to rather than to whoever's spell is running.
  #
  # The travel alerts are why: they're computed by Rocco's spells (his car, his
  # address book) and may be about an event on somebody else's calendar, where
  # "leave by 5:30" is no use to the person not going.
  describe "saying an event" do
    let(:owner)   { User.me }
    let(:partner) { create(:user, phone: "5550000201") }
    let!(:owner_convo)   { owner.conversations.create!(mode: :familiar, name: "Byte") }
    let!(:partner_convo) { partner.conversations.create!(mode: :familiar, name: "Moss") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      allow(::AgendaTravelChainSyncWorker).to receive(:perform_async).and_return(nil)
      allow(::Arcana).to receive(:invoke)
    end

    def event_on(agenda)
      agenda.agenda_items.create!(
        kind:     :event,
        name:     "Dinner",
        start_at: 1.day.from_now,
        end_at:   1.day.from_now + 1.hour,
        location: "Ruth's Chris",
      )
    end

    def say_event(item, message, as: owner)
      ::Arcana.cast(as, <<~ARCANA, {})
        told = Familiar.sayEvent(#{item.id}, "#{message}")::Numeric
      ARCANA
    end

    def bodies_for(convo)
      convo.messages.reload.map(&:body)
    end

    it "validates as Arcana" do
      code = <<~'ARCANA'
        eid = Numeric.new(4)::Numeric
        told = Familiar.sayEvent(eid, "Leave by 5:30 to make dinner")::Numeric
      ARCANA
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    describe "a personal calendar" do
      let(:agenda) { owner.agendas.create!(name: "Work") }

      it "tells the owner and returns the count" do
        ctx = say_event(event_on(agenda), "Leave by 5:30")

        expect(ctx.ctx[:vars][:told][:value]).to eq(1)
        expect(bodies_for(owner_convo)).to eq(["Leave by 5:30"])
      end

      # The rule the user asked for in as many words: personal calendars reach
      # only the relevant person, even when they're shared.
      it "still tells only the owner when it's shared with an editor" do
        agenda.agenda_shares.create!(user: partner, permission: :editor)
        say_event(event_on(agenda), "Leave by 5:30")

        expect(bodies_for(owner_convo)).to eq(["Leave by 5:30"])
        expect(bodies_for(partner_convo)).to be_empty
      end
    end

    describe "a joint calendar" do
      let(:agenda) { owner.agendas.create!(name: "Ours") }

      before { agenda.agenda_shares.create!(user: partner, permission: :owner) }

      it "tells everyone whose calendar it is" do
        ctx = say_event(event_on(agenda), "Leave by 5:30")

        expect(ctx.ctx[:vars][:told][:value]).to eq(2)
        expect(bodies_for(owner_convo)).to eq(["Leave by 5:30"])
        expect(bodies_for(partner_convo)).to eq(["Leave by 5:30"])
      end
    end

    # The reverse case: a calendar shared IN to the person whose spell is
    # computing the drive. The alert is about her day, so it goes to her.
    describe "somebody else's calendar, shared in" do
      let(:agenda) { partner.agendas.create!(name: "Hers") }

      before { agenda.agenda_shares.create!(user: owner, permission: :viewer) }

      it "tells its owner, not the person running the spell" do
        say_event(event_on(agenda), "Leave by 5:30")

        expect(bodies_for(partner_convo)).to eq(["Leave by 5:30"])
        expect(bodies_for(owner_convo)).to be_empty
      end
    end

    describe "somebody else's calendar, asked to it" do
      let(:agenda) { partner.agendas.create!(name: "Hers") }
      let(:item) { event_on(agenda) }

      before { allow(AgendaInvitationNotifyWorker).to receive(:perform_async) }

      def ask(status, household: true)
        owner.chore_household.memberships.create!(user: partner) if household
        item.invitations.create!(user: owner, status: status)
      end

      it "tells someone from the household who said they're going, beside its owner" do
        ask(:accepted)
        ctx = say_event(item, "Leave by 5:30")

        expect(ctx.ctx[:vars][:told][:value]).to eq(2)
        expect(bodies_for(owner_convo)).to eq(["Leave by 5:30"])
        expect(bodies_for(partner_convo)).to eq(["Leave by 5:30"])
      end

      it "leaves out anyone who hasn't said they're going" do
        ask(:needs_action)
        say_event(item, "Leave by 5:30")

        expect(bodies_for(owner_convo)).to be_empty
      end

      it "leaves out a guest from another household, who leaves from another home" do
        ask(:accepted, household: false)
        say_event(item, "Leave by 5:30")

        expect(bodies_for(owner_convo)).to be_empty
        expect(bodies_for(partner_convo)).to eq(["Leave by 5:30"])
      end
    end

    describe "nobody to tell" do
      let(:agenda) { owner.agendas.create!(name: "Work") }

      # Missing beats wrong: a stale invocation for a deleted event has no audience
      # to infer, so it reaches nobody and says so.
      it "returns 0 for an event that can't be resolved" do
        ctx = ::Arcana.cast(owner, <<~'ARCANA', {})
          told = Familiar.sayEvent(0, "Leave by 5:30")::Numeric
        ARCANA

        expect(ctx.ctx[:vars][:told][:value]).to eq(0)
        expect(Message.count).to eq(0)
      end

      it "returns 0 on a blank message" do
        ctx = say_event(event_on(agenda), "   ")

        expect(ctx.ctx[:vars][:told][:value]).to eq(0)
        expect(Message.count).to eq(0)
      end

      # No companion gets spun up by a notification.
      it "skips a co-owner who has never opened Familiar" do
        stranger = create(:user, phone: "5550000202")
        agenda.agenda_shares.create!(user: stranger, permission: :owner)
        ctx = say_event(event_on(agenda), "Leave by 5:30")

        expect(ctx.ctx[:vars][:told][:value]).to eq(1)
        expect(stranger.conversations.count).to eq(0)
      end

      it "returns 0 for an event on a calendar the spell can't see" do
        hidden = partner.agendas.create!(name: "Private")
        ctx = say_event(event_on(hidden), "Leave by 5:30")

        expect(ctx.ctx[:vars][:told][:value]).to eq(0)
        expect(Message.count).to eq(0)
      end
    end

    it "lands verbatim, with no model turn" do
      agenda = owner.agendas.create!(name: "Work")
      expect(FamiliarDeliverWorker).not_to receive(:perform_async)

      say_event(event_on(agenda), "Leave by 5:30")

      message = owner_convo.messages.last
      expect(message.direction).to eq("inbound")
      expect(message.metadata).to include("kind" => "familiar", "source" => "arcana")
    end
  end

  # Something OUTSTANDING, rather than something that happened. The thing that
  # notices and the thing that clears are rarely the same spell, so the key is
  # the whole of the coupling between them.
  describe "#omen / #resolve" do
    let(:owner) { User.me }
    let!(:owner_convo) { owner.conversations.create!(mode: :familiar, name: "Byte") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    it "validates" do
      code = <<~'ARCANA'
        a1 = Familiar.omen("laundry-gate", "The laundry gate is open")::Boolean
        a2 = Familiar.resolve("laundry-gate", "Laundry gate is shut")::Boolean
      ARCANA

      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    it "opens one, holds it to a single bubble, and closes it where it stands" do
      ctx = ::Arcana.cast(owner, <<~'ARCANA', {})
        opened = Familiar.omen("laundry-gate", "The laundry gate is open")::Boolean
        again = Familiar.omen("laundry-gate", "The laundry gate is still open")::Boolean
        closed = Familiar.resolve("laundry-gate", "Laundry gate is shut")::Boolean
        nothing = Familiar.resolve("laundry-gate", "Laundry gate is shut")::Boolean
      ARCANA

      expect(ctx.ctx[:vars][:opened][:value]).to be(true)
      expect(ctx.ctx[:vars][:again][:value]).to be(true)
      expect(ctx.ctx[:vars][:closed][:value]).to be(true)
      # Nothing was open by then, which is how a scheduled check tells that it
      # cleared something from that it was already fine.
      expect(ctx.ctx[:vars][:nothing][:value]).to be(false)

      expect(owner_convo.messages.count).to eq(1)
      message = owner_convo.messages.last
      expect(message.body).to eq("Laundry gate is shut")
      expect(message.metadata["kind"]).to eq("omen")
      expect(message.metadata.dig("omen", "status")).to eq("resolved")
      expect(message.metadata.dig("omen", "count")).to eq(2)
    end

    it "answers false when there is nothing to say" do
      ctx = ::Arcana.cast(owner, <<~'ARCANA', {})
        blank = Familiar.omen("   ", "The laundry gate is open")::Boolean
        wordless = Familiar.omen("laundry-gate", "  ")::Boolean
      ARCANA

      expect(ctx.ctx[:vars][:blank][:value]).to be(false)
      expect(ctx.ctx[:vars][:wordless][:value]).to be(false)
      expect(Message.count).to eq(0)
    end

    # A shared spell runs as its OWNER, and an omen raised on somebody else's
    # behalf has to land in THEIR thread — same rule every other method here
    # follows through `recipient`.
    it "speaks to whoever asked, not to whoever owns the spell" do
      asker = create(:user)
      asker.conversations.create!(mode: :familiar, name: "Suki")

      ::Arcana.cast(owner, <<~'ARCANA', {}, auth: :familiar, auth_id: asker.id)
        opened = Familiar.omen("laundry-gate", "The laundry gate is open")::Boolean
      ARCANA

      expect(Omen.open_for(asker, "laundry-gate")).to be_present
      expect(owner_convo.messages.count).to eq(0)
    end

    # Rocco: "Let's send an alert to Moss/Chelsea for the Laundry Gate as well."
    #
    # An open gate is open for whoever walks past it, and the person who can
    # shut it is whoever happens to be home - so a household condition is a real
    # shape rather than a special case for this one sensor.
    describe "who it is for" do
      let(:housemate) { create(:user, username: "sandboxchelsea") }
      let(:house) { owner.reload.chore_household }

      before do
        share_chore_household!(owner, housemate)
        housemate.conversations.create!(mode: :familiar, name: "Moss")
      end

      def run(code)
        ::Arcana.cast(owner, code, {})
      end

      it "gives everyone in the house their own bubble under the same key" do
        ctx = run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("house")::String
          })::Boolean
        ARCANA

        expect(ctx.ctx[:vars][:opened][:value]).to be(true)
        expect(Omen.open_for(owner, "laundry-gate")).to be_present
        expect(Omen.open_for(housemate, "laundry-gate")).to be_present
      end

      # The point of doing it under one key: whoever shuts the gate clears it
      # for both of them, and nobody is left looking at a warning about
      # something already dealt with.
      it "clears every one of them at once" do
        ctx = run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("house")::String
          })::Boolean
          closed = Familiar.resolve("laundry-gate", "Laundry gate is shut", "house")::Boolean
        ARCANA

        expect(ctx.ctx[:vars][:closed][:value]).to be(true)
        expect(Omen.open_for(owner, "laundry-gate")).to be_nil
        expect(Omen.open_for(housemate, "laundry-gate")).to be_nil
        expect(housemate.messages.last.body).to eq("Laundry gate is shut")
      end

      # The shape this was actually built for: the two people a condition
      # concerns, not the whole roster. A housemate with nothing to do with the
      # dog doesn't need a warning about the dog, and the way that goes wrong is
      # an omen somebody learns to swipe away.
      it "takes a list, so it can be the two people it concerns" do
        outsider = create(:user, username: "sandboxlodger")
        share_chore_household!(owner, outsider)
        outsider.conversations.create!(mode: :familiar, name: "Glimmer")

        run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("me")::String
            openedChelsea = Keyword.who("Chelsea")::String
          })::Boolean
        ARCANA

        expect(Omen.open_for(owner, "laundry-gate")).to be_present
        expect(Omen.open_for(housemate, "laundry-gate")).to be_present
        expect(Omen.open_for(outsider, "laundry-gate")).to be_nil
      end

      it "reaches one person by name" do
        run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("chelsea")::String
          })::Boolean
        ARCANA

        expect(Omen.open_for(housemate, "laundry-gate")).to be_present
        expect(Omen.open_for(owner, "laundry-gate")).to be_nil
      end

      # Reaching the wrong person is worse than reaching nobody, so a name that
      # matches nobody is a false rather than a fallback onto the owner.
      it "reaches nobody at all for a name nobody goes by" do
        ctx = run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("nigel")::String
          })::Boolean
        ARCANA

        expect(ctx.ctx[:vars][:opened][:value]).to be(false)
        expect(Omen.count).to eq(0)
      end

      # Nobody gets a companion spun up for them by a notification - same gate
      # `audience` uses for the travel alerts.
      it "skips a housemate with no companion thread" do
        outsider = create(:user, username: "sandboxlodger")
        share_chore_household!(owner, outsider)

        run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open", {
            openedWho = Keyword.who("house")::String
          })::Boolean
        ARCANA

        expect(Omen.open_for(outsider, "laundry-gate")).to be_nil
      end

      it "still means just them when the argument is left off" do
        run(<<~'ARCANA')
          opened = Familiar.omen("laundry-gate", "The laundry gate is open")::Boolean
        ARCANA

        expect(Omen.open_for(owner, "laundry-gate")).to be_present
        expect(Omen.open_for(housemate, "laundry-gate")).to be_nil
      end

      it "validates with the audience given" do
        code = <<~'ARCANA'
          a1 = Familiar.omen("laundry-gate", "The laundry gate is open", {
            a1Who = Keyword.who("house")::String
          })::Boolean
          a2 = Familiar.resolve("laundry-gate", "Laundry gate is shut", "house")::Boolean
        ARCANA

        expect { Arcana::Validator.validate!(code) }.not_to raise_error
      end

      # A question with buttons for the two people it concerns. Each press
      # invokes a spell; one press, or the thing happening by itself, settles
      # every copy.
      describe "#message / #button / #resolveMessage" do
        let(:send_code) {
          <<~'ARCANA'
            closeData = Hash.new({
              kDir = Keyval.new("direction", "close")::Keyval
            })::Hash
            sent = Familiar.message("door-open", "The door is open!", {
              toMe = Keyword.who("me")::String
              toChelsea = Keyword.who("Chelsea")::String
              closeBtn = Familiar.button("Close the door", {
                closeInvoke = Keyword.invoke("door")::String
                closeWith = Keyword.data(closeData)::Hash
                closeColor = Keyword.color("#E25822")::String
              })::Hash
              leaveBtn = Familiar.button("Leave it", {
                leaveInvoke = Keyword.invoke("door")::String
                leaveSaid = Keyword.resolved("Leaving it open")::String
              })::Hash
            })::Numeric
          ARCANA
        }

        before { allow(Arcana).to receive(:invoke).and_call_original }

        def action_for(user)
          ConversationAction.find_by(user: user, talent_name: Familiar::MessageButtons::TALENT_NAME)
        end

        def press(user, id)
          action = action_for(user)
          button = Familiar::MessageButtons.button_for(action, id)
          action.apply_decision!(value: id, source: :user)
          Familiar::MessageButtons.tapped!(action, button, user)
        end

        it "validates" do
          code = send_code + <<~'ARCANA'
            done = Familiar.resolveMessage("door-open", "The door is shut", "me, Chelsea")::Boolean
          ARCANA

          expect { Arcana::Validator.validate!(code) }.not_to raise_error
        end

        it "sends each of them a message with the buttons under it" do
          ctx = run(send_code)

          expect(ctx.ctx[:vars][:sent][:value]).to eq(2)
          [owner, housemate].each do |user|
            meta = action_for(user).message.metadata
            expect(meta).to include("talent_name" => Familiar::MessageButtons::TALENT_NAME, "action_state" => "pending")
            expect(meta["buttons"]).to eq([
              { "id" => 1, "label" => "Close the door", "color" => "#e25822" },
              { "id" => 2, "label" => "Leave it" },
            ])
          end
          expect(Omen.count).to eq(0)
        end

        it "invokes as the owner and settles both copies when either presses" do
          run(send_code)
          press(housemate, 1)

          expect(Arcana).to have_received(:invoke).with(
            owner, "door", { "direction" => "close", "pressed_by" => housemate.first_name }, auth: :invoke,
          )
          expect(action_for(owner).reload).to be_decided
          expect(action_for(owner).message.reload.metadata["buttons_outcome"]).to(
            eq("#{housemate.first_name} pressed \"Close the door\""),
          )
          expect(action_for(housemate).message.reload.metadata["buttons_outcome"]).to(
            eq("You pressed \"Close the door\""),
          )
        end

        it "shows a button's own words when it gives them" do
          run(send_code)
          press(owner, 2)

          expect(action_for(housemate).message.reload.metadata["buttons_outcome"]).to eq("Leaving it open")
        end

        it "leaves the other copy waiting when the button doesn't resolve" do
          run(send_code.sub('leaveSaid = Keyword.resolved("Leaving it open")::String', 'leaveKeep = Keyword.resolve(false)::Boolean'))
          press(owner, 2)

          expect(action_for(housemate).reload).to be_pending
        end

        it "settles every copy from another spell" do
          run(send_code)
          ctx = run('done = Familiar.resolveMessage("door-open", "The door is closing", "me, Chelsea")::Boolean')

          expect(ctx.ctx[:vars][:done][:value]).to be(true)
          expect(action_for(housemate).reload).to be_decided
          expect(action_for(housemate).message.reload.metadata["buttons_outcome"]).to eq("The door is closing")
          expect(Arcana).not_to have_received(:invoke).with(owner, "door", anything)
        end

        it "replaces the copy still waiting when it's sent again" do
          run(send_code)
          first = action_for(owner)
          run(send_code)

          expect(first.reload).to be_decided
          expect(ConversationAction.pending.where(user: owner, talent_name: Familiar::MessageButtons::TALENT_NAME).count).to eq(1)
        end

        it "fails the spell for a button with nothing to fire" do
          ctx = run(send_code.sub('closeInvoke = Keyword.invoke("door")::String', ""))

          expect(ctx.ctx[:error]).to match(/"Close the door" button needs a scope/)
          expect(Message.where(conversation: owner_convo).count).to eq(0)
        end
      end
    end
  end

  # The hero's OTHER notice - a chip pinned top-right, not the omen bar. A
  # standing marker on the hero itself while a condition is true, gone the
  # moment it isn't. Backed by BackgroundProcess, same rows the process chips
  # ride on.
  describe "#notice" do
    let(:owner) { User.me }
    let!(:convo) { owner.conversations.create!(mode: :familiar, name: "Byte") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def run(code)
      ::Arcana.cast(owner, code, {})
    end

    it "validates" do
      code = <<~'ARCANA'
        a1 = Familiar.notice("Print started")::Boolean
        a2 = Familiar.notice("Car: Arrived at Home", {
          i = Keyword.icon("🚗")::String
          c = Keyword.color("green")::String
          p = Keyword.push(true)::Boolean
        })::Boolean
      ARCANA

      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    it "posts a banner that isn't unread and doesn't buzz, its opening glyph as the icon" do
      ctx = run(<<~'ARCANA')
        ok = Familiar.notice("🚗 Car: Arrived at **Home**")::Boolean
      ARCANA

      expect(ctx.ctx[:vars][:ok][:value]).to be(true)
      notice = convo.messages.last
      expect(notice.body).to eq("Car: Arrived at **Home**")
      expect(notice.metadata).to include("kind" => "familiar_notice", "icon" => "🚗", "source" => "arcana")
      expect(convo.messages.readable).not_to include(notice)
      expect(WebPushNotifications).not_to have_received(:send_to_familiar)
    end

    it "takes an icon, a colour and a push from its block" do
      run(<<~'ARCANA')
        ok = Familiar.notice("Print started", {
          i = Keyword.icon("🖨️")::String
          c = Keyword.color("amber")::String
          p = Keyword.push(true)::Boolean
        })::Boolean
      ARCANA

      notice = convo.messages.last
      expect(notice.body).to eq("Print started")
      expect(notice.metadata).to include("icon" => "🖨️", "color" => "#d29922")
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(hash_including(title: "🖨️ Print started"))
    end

    it "reaches nobody for a name nobody goes by" do
      ctx = run(<<~'ARCANA')
        ok = Familiar.notice("Print started", {
          w = Keyword.who("Nobody")::String
        })::Boolean
      ARCANA

      expect(ctx.ctx[:vars][:ok][:value]).to be(false)
      expect(convo.messages).to be_empty
    end
  end

  describe "#miniOmen / #clearMiniOmen" do
    let(:owner) { User.me }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def run(code, auth: nil, auth_id: nil)
      ::Arcana.cast(owner, code, {}, auth: auth, auth_id: auth_id)
    end

    it "validates" do
      code = <<~'ARCANA'
        a1 = Familiar.miniOmen("laundry-gate", "Laundry gate open")::Boolean
        a2 = Familiar.clearMiniOmen("laundry-gate")::Boolean
      ARCANA

      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    it "puts up one waiting chip, holds it to a single row, and clears it" do
      ctx = run(<<~'ARCANA')
        up = Familiar.miniOmen("laundry-gate", "Laundry gate open", "dog is loose")::Boolean
        again = Familiar.miniOmen("laundry-gate", "Laundry gate open", "dog is loose")::Boolean
        gone = Familiar.clearMiniOmen("laundry-gate")::Boolean
        nothing = Familiar.clearMiniOmen("laundry-gate")::Boolean
      ARCANA

      expect(ctx.ctx[:vars][:up][:value]).to be(true)
      expect(ctx.ctx[:vars][:again][:value]).to be(true)
      expect(ctx.ctx[:vars][:gone][:value]).to be(true)
      # Nothing was live by then - the way a scheduled re-check tells "I just
      # cleared one" from "already fine".
      expect(ctx.ctx[:vars][:nothing][:value]).to be(false)

      # One row, settled rather than deleted, carrying its last words.
      expect(BackgroundProcess.where(user: owner, key: "laundry-gate").count).to eq(1)
      expect(BackgroundProcess.live_find(owner, "laundry-gate")).to be_nil
      chip = BackgroundProcess.where(user: owner, key: "laundry-gate").last
      expect(chip.name).to eq("Laundry gate open")
      expect(chip.detail).to eq("dog is loose")
      expect(chip.source).to eq("arcana")
    end

    # A chip for a state someone is in: coloured, ahead of the rest, and its ×
    # invokes a spell so letting go of it ends the state.
    it "takes a colour, a pin and a scope for its ×" do
      run(<<~'ARCANA')
        better = Hash.keyval("action", "better")::Hash
        up = Familiar.miniOmen("sick", "Sick", "since Thursday", "", {
          c = Keyword.color("green")::String
          p = Keyword.pinned(true)::Boolean
          t = Keyword.invoke("sick")::String
          d = Keyword.data(better)::Hash
          tp = Keyword.tap("sick")::String
          td = Keyword.tapData(better)::Hash
        })::Boolean
      ARCANA

      chip = BackgroundProcess.live_find(owner, "sick")
      expect(chip.serialize).to include(color: "#3fb950", pinned: true, tappable: true)
      expect(chip.metadata).to include(
        "invoke" => "sick", "data" => { "action" => "better" }, "owner_id" => owner.id,
        "tap" => "sick", "tap_data" => { "action" => "better" }
      )
    end

    it "runs a timed chip for its guess, or longer when a recent run was slower", :aggregate_failures do
      code = <<~'ARCANA'
        up = Familiar.miniOmen("deploy", "Deploying…", "", "", {
          e = Keyword.expect(180)::Numeric
        })::Boolean
      ARCANA
      expect { Arcana::Validator.validate!(code) }.not_to raise_error

      run(code)
      chip = BackgroundProcess.live_find(owner, "deploy")
      expect(chip.state).to eq("running")
      expect(chip.serialize[:expected]).to eq(180)

      chip.update!(started_at: 2.minutes.ago)
      chip.finish!
      run(code)
      chip = BackgroundProcess.live_find(owner, "deploy")
      expect(chip.serialize[:expected]).to eq(180)

      chip.update!(started_at: 4.minutes.ago)
      chip.finish!
      run(code)
      expect(BackgroundProcess.live_find(owner, "deploy").serialize[:expected]).to eq(240)
    end

    it "takes the block straight after the label too" do
      run(<<~'ARCANA')
        up = Familiar.miniOmen("sick", "Sick", {
          c = Keyword.color("#112233")::String
        })::Boolean
      ARCANA

      chip = BackgroundProcess.live_find(owner, "sick")
      expect(chip.detail).to be_nil
      expect(chip.metadata["color"]).to eq("#112233")
    end

    it "lets go of a chip from code without invoking its scope" do
      allow(Arcana).to receive(:invoke)
      run(<<~'ARCANA')
        up = Familiar.miniOmen("sick", "Sick", "", "", {
          t = Keyword.invoke("sick")::String
        })::Boolean
        gone = Familiar.clearMiniOmen("sick")::Boolean
      ARCANA

      expect(BackgroundProcess.live_find(owner, "sick")).to be_nil
      expect(Arcana).not_to have_received(:invoke)
    end

    # waiting/failed are exempt from the stale + age-out sweeps, so a standing
    # condition stays on the strip until something clears it.
    it "raises the chip as waiting, not running" do
      run(<<~'ARCANA')
        up = Familiar.miniOmen("laundry-gate", "Laundry gate open")::Boolean
      ARCANA

      expect(BackgroundProcess.live_find(owner, "laundry-gate")).to be_waiting
    end

    # Same recipient rule as omen: a shared spell runs as its owner, but a chip
    # raised on somebody else's behalf belongs on THEIR hero.
    it "puts the chip on whoever asked, not whoever owns the spell" do
      asker = create(:user)

      run(<<~'ARCANA', auth: :familiar, auth_id: asker.id)
        up = Familiar.miniOmen("laundry-gate", "Laundry gate open")::Boolean
      ARCANA

      expect(BackgroundProcess.live_find(asker, "laundry-gate")).to be_present
      expect(BackgroundProcess.live_find(owner, "laundry-gate")).to be_nil
    end

    # A hearth's spell button passes the hearth it was pressed on, so the loop the
    # spell starts shows on that hearth and no other.
    it "puts a rotation on the hearth whose button ran the spell" do
      code = <<~ARCANA
        r = Familiar.rotate("laundry", "Rotate Laundry", 75, "minutes", "Rotated", "", "")::Boolean
      ARCANA
      Sidekiq::Testing.fake! { ::Arcana.cast(owner, code, { "execute" => true, "hearth_id" => 42 }) }

      timer = Familiar::RotationTimer.live_timer(owner, "laundry")
      expect(Familiar::Timers.hearth_id(timer)).to eq(42)
    end

    it "starts a timer on a named hearth, or on any hearth watching its groups" do
      hearth = owner.conversations.create!(mode: :familiar, name: "Kitchen", metadata: { "hearth" => true })
      code = <<~ARCANA
        a = Familiar.timer(10, "minutes", {
          aLabel = Keyword.label("Pasta")::String
          aHearth = Keyword.hearth("Kitchen")::String
        })::Boolean
        b = Familiar.timer(5, "minutes", {
          bLabel = Keyword.label("Tea")::String
          bHome = Keyword.groups("Home")::String
          bWhisper = Keyword.groups("Whisper")::String
        })::Boolean
      ARCANA
      Sidekiq::Testing.fake! { ::Arcana.cast(owner, code) }

      pasta = owner.timers.find_by(name: "Pasta")
      tea   = owner.timers.find_by(name: "Tea")
      expect(pasta.duration_ms).to eq(600_000)
      expect(Familiar::Timers.hearth_id(pasta)).to eq(hearth.id)
      expect(Familiar::Timers.groups(tea)).to eq(%w[Home Whisper])
    end

    it "validates Familiar.timer Arcana" do
      expect {
        Arcana::Validator.validate!(
          <<~ARCANA,
            a = Familiar.timer(10, "minutes", {
              aLabel = Keyword.label("Pasta")::String
              aGroups = Keyword.groups("Home")::String
            })::Boolean
          ARCANA
        )
      }.not_to raise_error
    end

    it "takes its optional settings as a block, strength included, and leaves out what it does not use" do
      Arcana::Validator.validate!(
        <<~ARCANA,
          a = Familiar.dream("food", "Foodies!", {
            aGroups = Keyword.groups("Whisper")::String
            aFace = Keyword.face("thinking")::String
            aStrength = Keyword.strength(45)::Numeric
          })::Boolean
          b = Familiar.hearthOmen("gate", "Gate open", {
            bGroups = Keyword.groups("Whisper")::String
            bFace = Keyword.face("pounce")::String
          })::Boolean
        ARCANA
      )
      run(<<~ARCANA)
        a = Familiar.dream("food", "Foodies!", {
          aGroups = Keyword.groups("Whisper")::String
          aFace = Keyword.face("thinking")::String
          aStrength = Keyword.strength(45)::Numeric
        })::Boolean
        b = Familiar.hearthOmen("gate", "Gate open", {
          bGroups = Keyword.groups("Whisper")::String
          bFace = Keyword.face("pounce")::String
        })::Boolean
      ARCANA

      expect(Omen.open_for(owner, "food").strength).to eq(45)
      expect(Omen.open_for(owner, "gate").strength).to eq(Familiar::FaceStrength::OMEN)
    end

    it "holds a mood with no words, from the axes given, until it is resolved" do
      code = <<~ARCANA
        a = Familiar.mood("busy", {
          aGroups = Keyword.groups("Whisper")::String
          aWarmth = Keyword.warmth(0.7)::Slider
          aPlay = Keyword.play(0.5)::Slider
          aStrain = Keyword.strain(1.4)::Slider
          aReach = Keyword.reach(0.1)::Slider
          aStrength = Keyword.strength(60)::Numeric
        })::Boolean
      ARCANA
      Arcana::Validator.validate!(code)
      run(code)

      held = Omen.open_for(owner, "busy")
      expect(held.body).to eq("")
      expect(held).to be_hearth_only
      expect(held.mood).to eq("warmth" => 0.7, "play" => 0.5, "strain" => 1.0, "reach" => 0.1)
      expect(held.strength).to eq(60)
      expect(held.strip_wire["faces"]).to include("byte", "tiko", "moss")

      run(%(a = Familiar.resolve("busy", "", "")::Boolean))
      expect(Omen.open_for(owner, "busy")).to be_nil
    end

    it "takes any face by name, and notes one no pet has without failing" do
      ran = run(<<~ARCANA)
        a = Familiar.hearthOmen("gate", "Gate open", {
          aFace = Keyword.face("eager")::String
        })::Boolean
        b = Familiar.mood("typo", {
          bGroups = Keyword.groups("Whisper")::String
          bFace = Keyword.face("eagre")::String
          bStrength = Keyword.strength(30)::Numeric
        })::Boolean
      ARCANA

      expect(ran.ctx[:error]).to be_blank
      expect(ran.ctx[:output]).to include(%(No pet has a face called "eagre" - they keep to their own feelings))
      gate = Omen.open_for(owner, "gate")
      expect(gate.face_for(:byte)).to eq("eager")
      expect(gate.face_for(:tiko)).to be_nil
      typo = Omen.open_for(owner, "typo")
      expect(typo).to be_look_only
      expect(typo.faces).to eq({})
    end

    describe "#yell" do
      let!(:kitchen) {
        owner.conversations.create!(
          mode: :familiar, name: "Kitchen", metadata: { "hearth" => true, "chore_tags" => ["Chores"] },
        )
      }

      # Sidekiq runs inline in specs, which would stop a timed yell at once.
      before { allow(FamiliarHearthYellExpireWorker).to receive(:perform_at) }

      it "yells on the hearth it names until resolve stops it" do
        code = <<~ARCANA
          chime = Sound.new({
            chimeHigh = SoundNote.beep(320, 523, 0.55, "sine")::SoundNote
            chimeLow = SoundNote.beep(220, 392, 0.6, "sine")::SoundNote
          })::Sound
          a = Familiar.yell("dinner", "🍕 Dinner's ready", {
            aHearth = Keyword.hearth("Kitchen")::String
            aSound = Keyword.sound(chime)::Sound
            aRepeat = Keyword.repeat(true)::Boolean
            aMinutes = Keyword.minutes(10)::Numeric
          })::Boolean
        ARCANA
        Arcana::Validator.validate!(code)
        ran = run(code)

        expect(ran.ctx[:error]).to be_blank
        expect(ran.ctx[:vars][:a][:value]).to be(true)
        yell = Familiar::HearthYell.yells(kitchen.reload)["dinner"]
        expect(yell).to include(
          "body"   => "Dinner's ready",
          "icon"   => "🍕",
          "sound"  => [[320, 523.0, 0.55, "sine"], [220, 392.0, 0.6, "sine"]],
          "repeat" => true,
        )
        expect(yell["expires_at"]).to be_present
        expect(FamiliarHearthYellExpireWorker).to have_received(:perform_at).with(anything, kitchen.id, "dinner", yell["raised_at"])
        expect(Omen.open_for(owner, "dinner")).to be_nil

        ran = run(<<~ARCANA)
          b = Familiar.resolve("dinner", "", "")::Boolean
        ARCANA
        expect(ran.ctx[:vars][:b][:value]).to be(true)
        expect(Familiar::HearthYell.yells(kitchen.reload)).to be_empty
      end

      it "yells nowhere without a hearth it knows, and says which ones it does" do
        ran = run(<<~ARCANA)
          a = Familiar.yell("dinner", "Dinner's ready", {})::Boolean
          b = Familiar.yell("dinner", "Dinner's ready", {
            hGarage = Keyword.hearth("Garage")::String
          })::Boolean
        ARCANA

        expect(ran.ctx[:vars][:a][:value]).to be(false)
        expect(ran.ctx[:vars][:b][:value]).to be(false)
        expect(ran.ctx[:output]).to include("No hearth named to yell on - hearths: Kitchen (Byte)")
        expect(ran.ctx[:output]).to include(%(No hearth called "Garage" - hearths: Kitchen (Byte)))
        expect(Familiar::HearthYell.yells(kitchen.reload)).to be_empty
      end
    end

    describe "#sound" do
      let!(:kitchen) {
        owner.conversations.create!(
          mode: :familiar, name: "Kitchen", metadata: { "hearth" => true, "chore_tags" => ["All"] },
        )
      }
      let!(:office) {
        owner.conversations.create!(
          mode: :familiar, name: "Office", metadata: { "hearth" => true, "chore_tags" => ["All"] },
        )
      }
      let(:sent) { [] }

      before {
        allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| sent << payload[:data] }
      }

      it "sends the notes it was built from to the hearth it names, and to no other hearth" do
        code = <<~ARCANA
          nap = Sound.new({
            napHigh = SoundNote.beep(400, 392, 0.9, "sine")::SoundNote
            napGap = SoundNote.rest(200)::SoundNote
            napLow = SoundNote.beep(600, 262, 0.87, "triangle")::SoundNote
          })::Sound
          long = nap.duration()::Numeric
          played = Familiar.sound("Kitchen", nap)::Boolean
        ARCANA
        Arcana::Validator.validate!(code)
        ran = run(code)

        expect(ran.ctx[:error]).to be_blank
        expect(ran.ctx[:vars][:played][:value]).to be(true)
        expect(ran.ctx[:vars][:long][:value]).to eq(1200)
        expect(sent).to eq([
          {
            kind:            :hearth_sound,
            conversation_id: kitchen.id,
            notes:           [[400, 392.0, 0.9, "sine"], [200, 0, 0, nil], [600, 262.0, 0.87, "triangle"]],
          },
        ])
      end

      it "plays nowhere for a hearth it doesn't know, or a sound with nothing to hear" do
        ran = run(<<~ARCANA)
          beepOnce = Sound.new({
            beepNote = SoundNote.beep(300, 440, 0.5, "sine")::SoundNote
          })::Sound
          silence = Sound.new({
            pause = SoundNote.rest(500)::SoundNote
          })::Sound
          a = Familiar.sound("Garage", beepOnce)::Boolean
          b = Familiar.sound("Kitchen", silence)::Boolean
        ARCANA

        expect(ran.ctx[:vars][:a][:value]).to be(false)
        expect(ran.ctx[:vars][:b][:value]).to be(false)
        expect(ran.ctx[:output]).to include(
          %(No hearth called "Garage" - hearths: Kitchen (Byte), Office (Byte)),
        )
        expect(sent).to be_empty
      end
    end

    it "wears the face where a pet has it, and the mood where it doesn't" do
      run(<<~ARCANA)
        a = Familiar.mood("busy", {
          aFace = Keyword.face("nerd")::String
          aWarmth = Keyword.warmth(0.55)::Slider
          aPlay = Keyword.play(0.05)::Slider
          aWeight = Keyword.weight(0.2)::Slider
          aStrain = Keyword.strain(0)::Slider
          aReach = Keyword.reach(0.05)::Slider
        })::Boolean
      ARCANA

      faces = Omen.open_for(owner, "busy").faces
      expect(faces).to include("tiko" => "nerd", "byte" => "nerd", "moss" => "sleeping")
    end

    it "holds nothing for a mood with no axes, or a hearth omen with no words" do
      run(<<~ARCANA)
        a = Familiar.mood("busy", {
          aGroups = Keyword.groups("Whisper")::String
          aReach = Keyword.reach(0.1)::Slider
        })::Boolean
        b = Familiar.hearthOmen("gate", "", {
          bWarmth = Keyword.warmth(0.4)::Slider
        })::Boolean
      ARCANA

      expect(Omen.where(user: owner, key: %w[busy gate])).to be_empty
    end

    it "lets an omen carry a mood in place of a face" do
      run(<<~ARCANA)
        a = Familiar.hearthOmen("gate", "Gate open", {
          aGroups = Keyword.groups("Whisper")::String
          aFace = Keyword.face("pounce")::String
          aWarmth = Keyword.warmth(0.55)::Slider
          aPlay = Keyword.play(0.05)::Slider
          aWeight = Keyword.weight(0.2)::Slider
          aStrain = Keyword.strain(0)::Slider
          aReach = Keyword.reach(0.05)::Slider
        })::Boolean
      ARCANA

      expect(Omen.open_for(owner, "gate").face_for(:byte)).to eq("sleeping")
    end
  end

  # A form filled in by someone else can still hand the label to whoever prints.
  describe "#label" do
    let(:owner) { User.me }
    let(:chelsea) { FactoryBot.create(:user, username: "chelsea") }
    let!(:owner_convo) { owner.conversations.create!(mode: :familiar, name: "Byte") }
    let!(:box) { FactoryBot.create(:box, user: owner, name: "Camera bag") }

    def run(code, auth: nil, auth_id: nil)
      ::Arcana.cast(owner, code, {}, auth: auth, auth_id: auth_id)
    end

    def cards(convo) = convo.messages.select { |message| LabelPrinter::Card.card?(message) }

    it "puts the box's QR label card in the spell owner's thread, whoever filled the form in" do
      casting = run(<<~ARCANA, auth: :userpass, auth_id: chelsea.id)
        ok = Familiar.label("box", "#{box.param_key}", "", "")::Boolean
      ARCANA

      expect(casting.ctx.dig(:vars, :ok, :value)).to be(true)
      card = cards(owner_convo.reload).sole
      expect(LabelPrinter::Card.label(card)).to include(kind: "box", id: box.param_key, title: "Camera bag")
      expect(chelsea.conversations).to be_empty
    end

    it "takes other words above the code" do
      run(<<~ARCANA)
        ok = Familiar.label("box", "#{box.param_key}", "Camera Gear", "")::Boolean
      ARCANA

      expect(LabelPrinter::Card.label(cards(owner_convo.reload).sole)[:title]).to eq("Camera Gear")
    end

    it "answers false and posts nothing when who names nobody" do
      casting = run(<<~ARCANA)
        ok = Familiar.label("box", "#{box.param_key}", "", "nobody-by-that-name")::Boolean
      ARCANA

      expect(casting.ctx.dig(:vars, :ok, :value)).to be(false)
      expect(cards(owner_convo.reload)).to be_empty
    end
  end
end
