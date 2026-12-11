require "rails_helper"

RSpec.describe FamiliarController, type: :controller do
  describe "the controller" do
    let(:rocco) { User.me }

    before { allow(MacAgent).to receive(:deliver).and_return(nil) }

    describe "GET #show" do
      render_views

      # Rendered inline: the saved text size paints on the first frame, both
      # managers are drawer rows that open a dialog, the name slots are marked so
      # a thread switch can repaint them, and every pet's chrome ships once so
      # the switch needs no round trip.
      it "renders the owner's chat surface, its drawer dialogs, every mode and every pet", :aggregate_failures do
        rocco.update!(familiar_font_scale: 130)
        sign_in rocco

        get :show

        body = response.body
        expect(response).to be_successful
        expect(body).to include("familiar-app", "familiar-composer", 'data-kiosk="false"')
        expect(body).not_to include("familiar-kiosk-pad")
        expect(body).to include("data-familiar-open-rituals", "data-familiar-open-reminders")
        expect(body).to include("data-familiar-rituals-modal", "data-familiar-reminders-modal")
        expect(body).to include("data-familiar-open-settings", "data-familiar-settings-modal", "data-familiar-arcana-search")
        expect(body).to include("--familiar-font-scale: 1.3", "data-familiar-font-bigger")
        expect(body.scan("data-familiar-name-slot").length).to be >= 4
        expect(body).to include("data-familiar-themes=")
        expect(body.scan("data-familiar-pet-avatar").length).to be >= 2

        # Claude / Bash / Incantation hand off to the owner's Mac, so only the owner is offered them.
        expect(body).to include('value="claude"', 'value="bash"', 'value="speak"', 'name="familiar_theme"')
        Familiar::Themes.keys.each { |theme| expect(body).to include(%(value="#{theme}")) }

        # Adopting is a way to START a Claude thread, and hearths are reached from the drawer.
        expect(body).to include("data-familiar-new-adopt", "data-familiar-adopt-modal", %(href="/hearth"))
        expect(body).to include("data-familiar-menu-familiar", "data-familiar-modal")
        expect(body).not_to include("data-familiar-menu-adopt", "data-familiar-menu-hearth")
      end

      # A page visit is shown Familiar's About page; anything else is a bare 403.
      it "turns everyone else away to the About page" do
        sign_in create(:user)

        get :show

        expect(response).to redirect_to(playground_project_path(PlaygroundProject.find(:familiar)))
      end

      # Copy that names the companion names THIS thread's companion, and a
      # familiar-only member is offered no mode choice at all.
      it "lets Chelsea in, scoped to a Familiar conversation wearing her own pet" do
        chelsea = create(:user, id: 58_128)
        sign_in chelsea

        get :show

        expect(response).to be_successful
        expect(chelsea.conversations.reload.map(&:mode)).to all(eq("familiar"))
        expect(response.body).to include("<span data-familiar-name-slot>Moss</span>")
        expect(response.body).not_to include('value="bash"', 'value="speak"')
        expect(response.body).to include('name="mode" value="familiar"')
        expect(response.body).not_to include("data-familiar-new-adopt", "data-familiar-adopt-modal")
        expect(response.body).to include("data-familiar-menu-familiar")
      end

      # #show opens the most recently active thread, and wears that thread's
      # pet, not the account's default. The client may open a different one
      # from localStorage, so the account's own pet ships too.
      it "wears the open thread's pet, naming the account's own pet for threads with none" do
        sign_in rocco
        convo = rocco.conversations.create!(name: "with suki", mode: :familiar)
        convo.update!(familiar_theme: :suki, last_message_at: Time.current)

        get :show

        expect(response.body).to include('data-familiar-name="Suki"')
        expect(response.body).to include('content="Suki"')      # PWA home-screen title
        expect(response.body).to include("/suki.webmanifest")
        expect(response.body).to include('data-familiar-theme="suki"', 'data-default-familiar-theme="byte"')
      end

      # Without this, #show opens whichever thread has the newest message, which
      # is a different one any time a lookout fired somewhere else.
      describe "with a thread named in the URL" do
        let!(:familiar_thread) {
          rocco.conversations.create!(name: "mine", mode: :familiar).tap { |c|
            c.update!(familiar_theme: :byte, last_message_at: 1.hour.ago)
          }
        }
        let!(:suki_thread) {
          rocco.conversations.create!(name: "with suki", mode: :familiar).tap { |c|
            c.update!(familiar_theme: :suki, last_message_at: Time.current)
          }
        }

        before { sign_in rocco }

        # What the client boots from, so this is the thread that actually opens.
        def opened_id
          response.body[/data-initial-conversation-id="(\d+)"/, 1].to_i
        end

        it "opens it instead of the most recently active one" do
          get :show, params: { conversation_id: familiar_thread.id }

          expect(opened_id).to eq(familiar_thread.id)
          expect(response.body).to include('data-familiar-name="Byte"')
        end

        it "falls back to most-recent when none, someone else's, an archived or a garbage one is named" do
          theirs = create(:user).conversations.create!(name: "theirs", mode: :familiar)
          archived = rocco.conversations.create!(name: "old", mode: :familiar, archived: true)

          [{}, { conversation_id: theirs.id }, { conversation_id: archived.id }, { conversation_id: "nonsense" }].each do |params|
            get :show, params: params

            expect(response).to be_successful
            expect(opened_id).to eq(suki_thread.id), params.to_s
          end
        end

        # Familiar-only members never see claude threads in their list, so a link to
        # one must not become a back door into rendering it.
        it "ignores a thread the viewer isn't allowed to see" do
          chelsea = create(:user, id: 58_128)
          claude  = chelsea.conversations.create!(name: "shell", mode: :claude)
          sign_in chelsea

          get :show, params: { conversation_id: claude.id }

          expect(opened_id).not_to eq(claude.id)
          expect(chelsea.conversations.find(opened_id).mode).to eq("familiar")
        end
      end
    end

    # The wall tablet: the pet up top, the rituals pinned to the Quick grid as
    # buttons underneath, and nothing else. Same page and same controller as the
    # chat - what differs is what's on screen and which thread it opens.
    describe "GET #kiosk" do
      render_views

      def ritual!(name, position: nil, enabled: true, description: nil, monitor: nil)
        Ritual.create!(
          user:        rocco,
          name:        name,
          description: description,
          position:    position,
          enabled:     enabled,
          metadata:    monitor ? { "monitor" => monitor } : {},
          steps:       [Ritual.step(:message_partner, { to: "someone", message: "night" })],
        )
      end

      before { sign_in rocco }

      def button_names
        response.body.scan(/data-kiosk-ritual="\d+"[^>]*>([^<]+)</).flatten.map(&:strip)
      end

      # Only starred, enabled rituals, in the order they were dragged into; a
      # button shows only its name (the description is a hover title). A ritual
      # with a monitor key gets a LIVE button kiosk.js subscribes to. The service
      # worker refuses to cache a page without the shell marker.
      it "renders the wall pad with the pinned rituals as buttons", :aggregate_failures do
        ritual!("Wind Down", position: 1)
        ritual!("Prep Printer", position: 0, description: "Powers it on, waits, then preheats")
        ritual!("Almost Never")
        ritual!("Muted", position: 2, enabled: false)
        ritual!("Yoga Lights", position: 3, monitor: "yoga-lights")

        get :kiosk

        body = response.body
        expect(response).to be_successful
        expect(body).to include('data-kiosk="true"', "familiar-kiosk-pad", "data-kiosk-who")
        expect(body).to include('<meta name="familiar-shell" content="ok">')
        expect(button_names).to eq(["Prep Printer", "Wind Down", "Yoga Lights"])
        expect(body).not_to include("familiar-kiosk-btn-sub")
        expect(body).to include('title="Powers it on, waits, then preheats"')
        expect(body.scan("data-kiosk-monitor=").length).to eq(1)
        expect(body).to include('data-kiosk-monitor="yoga-lights"')
      end

      it "renders an empty pad when nothing is pinned" do
        ritual!("Saved but unstarred")

        get :kiosk

        expect(response).to be_successful
        expect(button_names).to be_empty
      end

      # There's no keyboard on a wall, and a claude or bash thread is nothing but
      # typing. #show opens whichever thread spoke most recently, which here would
      # have landed the tablet on a shell.
      it "opens a Familiar thread even when a claude one is newer" do
        familiar = rocco.conversations.create!(name: "wall", mode: :familiar, last_message_at: 1.hour.ago)
        rocco.conversations.create!(name: "shell", mode: :claude, last_message_at: Time.current)

        get :kiosk

        expect(response.body).to include(%(data-initial-conversation-id="#{familiar.id}"))
        expect(response.body).to include('data-active-mode="familiar"')
      end

      it "makes one when there's no Familiar thread to open" do
        rocco.conversations.destroy_all

        expect { get :kiosk }.to change { rocco.conversations.familiar.count }.by(1)
        expect(response).to be_successful
      end

      it "honours a thread named in the URL" do
        wanted = rocco.conversations.create!(name: "kitchen", mode: :familiar, last_message_at: 1.hour.ago)
        rocco.conversations.create!(name: "other", mode: :familiar, last_message_at: Time.current)

        get :kiosk, params: { conversation_id: wanted.id }

        expect(response.body).to include(%(data-initial-conversation-id="#{wanted.id}"))
      end

      # Which companion is on the wall IS which thread it's pinned to.
      describe "the thread it's been set to" do
        let!(:suki) {
          rocco.conversations.create!(name: "kitchen", mode: :familiar).tap { |c|
            c.update!(familiar_theme: :suki, last_message_at: 2.hours.ago)
          }
        }
        let!(:newest) {
          rocco.conversations.create!(name: "phone", mode: :familiar).tap { |c|
            c.update!(familiar_theme: :byte, last_message_at: Time.current)
          }
        }

        it "opens it, and wears its companion, over the one that spoke last" do
          Conversation.pin_kiosk!(suki)

          get :kiosk

          expect(response.body).to include(%(data-initial-conversation-id="#{suki.id}"))
          expect(response.body).to include('data-familiar-name="Suki"')
        end

        it "falls back to the newest when nothing is pinned, or the pinned one is archived" do
          get :kiosk
          expect(response.body).to include(%(data-initial-conversation-id="#{newest.id}"))

          Conversation.pin_kiosk!(suki)
          suki.update!(archived: true)
          get :kiosk
          expect(response.body).to include(%(data-initial-conversation-id="#{newest.id}"))
        end

        it "still lets the URL override it" do
          Conversation.pin_kiosk!(suki)

          get :kiosk, params: { conversation_id: newest.id }

          expect(response.body).to include(%(data-initial-conversation-id="#{newest.id}"))
        end
      end

      # An icon added from this page has to reopen the KIOSK. Both manifests are
      # the same pet, and start_url is the only thing separating them.
      it "points at the pet's kiosk manifest so an install comes back here" do
        convo = rocco.conversations.create!(name: "wall", mode: :familiar)
        convo.update!(familiar_theme: :suki, last_message_at: Time.current)

        get :kiosk

        expect(response.body).to include("/suki_kiosk.webmanifest")
        expect(response.body).not_to include(%(href="/suki.webmanifest"))
        expect(response.body).to include('content="Suki Kiosk"')
      end

      it "forbids anyone who can't open Familiar at all, and lets Chelsea put one on a wall" do
        sign_in create(:user)
        get :kiosk
        expect(response).to have_http_status(:forbidden)

        sign_in create(:user, id: 58_128)
        get :kiosk
        expect(response).to be_successful
      end
    end

    describe "POST #pin_kiosk_conversation" do
      before { sign_in rocco }

      def familiar!(name)
        rocco.conversations.create!(name: name, mode: :familiar)
      end

      # "Which one is out there" is a single fact, so pinning unpins the last.
      it "points the wall at the chosen thread, unpinning whichever was there before" do
        first  = familiar!("kitchen")
        second = familiar!("desk")
        Conversation.pin_kiosk!(first)

        post :pin_kiosk_conversation, params: { conversation_id: second.id }

        expect(response).to be_successful
        expect(rocco.conversations.kiosk.pluck(:id)).to eq([second.id])
      end

      # The kiosk can't show a claude thread.
      it "refuses a claude thread or someone else's" do
        claude = rocco.conversations.create!(name: "shell", mode: :claude)
        theirs = create(:user).conversations.create!(name: "theirs", mode: :familiar)

        [claude, theirs].each do |convo|
          post :pin_kiosk_conversation, params: { conversation_id: convo.id }

          expect(response).to have_http_status(:not_found)
          expect(convo.reload).not_to be_kiosk
        end
      end
    end

    describe "POST #pin_primary_conversation" do
      # Conversation ids, in the order they were pushed to the client.
      let(:broadcasts) { [] }

      before do
        sign_in rocco
        allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload|
          broadcasts << payload.dig(:data, :conversation)&.dig(:id)
        }
      end

      def familiar!(name)
        rocco.conversations.create!(name: name, mode: :familiar)
      end

      # Both rows have to repaint on a second device, or the one that lost it
      # keeps showing the marker.
      it "points everything self-initiated at the chosen thread, broadcasting loser and winner", :aggregate_failures do
        first  = familiar!("Byte")
        second = familiar!("Moss")
        Conversation.pin_primary!(first)

        post :pin_primary_conversation, params: { conversation_id: second.id }

        expect(response).to be_successful
        expect(rocco.conversations.primary.pluck(:id)).to eq([second.id])
        expect(Conversation.for_self_initiated(rocco)).to eq(second)
        expect(broadcasts).to include(first.id, second.id)
      end

      # A row predating the claim-on-create callback: nothing carries the flag, so
      # there is no row to repaint and the resolved id rides along on the new
      # one's own broadcast.
      it "doesn't broadcast a default holder that was never marked" do
        first  = familiar!("Byte")
        second = familiar!("Moss")
        rocco.conversations.update_all(primary_at: nil)

        post :pin_primary_conversation, params: { conversation_id: second.id }

        expect(broadcasts).to eq([second.id])
        expect(first.reload.primary_at).to be_nil
      end

      # Nothing self-initiated is ever sent to a claude or bash thread, so aiming
      # at one would point briefings at somewhere they can't arrive.
      it "refuses a claude thread" do
        claude = rocco.conversations.create!(name: "shell", mode: :claude)

        post :pin_primary_conversation, params: { conversation_id: claude.id }

        expect(response).to have_http_status(:not_found)
        expect(claude.reload).not_to be_primary
      end

      # Their own first thread claims primary on creation, so the thing to assert
      # is that OUR request changed nothing — not that the flag is absent.
      it "refuses someone else's" do
        theirs = create(:user).conversations.create!(name: "theirs", mode: :familiar)
        was    = theirs.reload.primary_at

        post :pin_primary_conversation, params: { conversation_id: theirs.id }

        expect(response).to have_http_status(:not_found)
        expect(theirs.reload.primary_at).to eq(was)
        expect(rocco.conversations.primary).to be_empty
      end

      it "reports the default, then the chosen one, on the conversations index" do
        first = familiar!("Byte")
        second = familiar!("Moss")

        get :list_conversations
        expect(response.parsed_body["primary_id"]).to eq(first.id)

        Conversation.pin_primary!(second)
        get :list_conversations
        expect(response.parsed_body["primary_id"]).to eq(second.id)
      end
    end

    describe "GET #claude_sessions" do
      it "lists the owner's sessions and nobody else's" do
        convo = rocco.conversations.create!(mode: :claude)
        allow(MacAgent).to receive(:list_claude_sessions).and_return([{ id: "abc" }])

        sign_in rocco
        get :claude_sessions, params: { conversation_id: convo.id }
        expect(JSON.parse(response.body)["sessions"]).to eq([{ "id" => "abc" }])

        chelsea = create(:user, id: 58_128)
        theirs = chelsea.conversations.create!(mode: :familiar)
        sign_in chelsea
        get :claude_sessions, params: { conversation_id: theirs.id }
        expect(response).to have_http_status(:not_found)
      end
    end

    describe "DELETE #delete_message" do
      before { sign_in rocco }

      let(:convo) { rocco.conversations.create!(name: :Familiar, mode: :familiar) }

      it "cancels a queued message" do
        msg = convo.messages.create!(user: rocco, direction: :outbound, body: "held", state: :queued)

        expect {
          delete :delete_message, params: { id: msg.id }
        }.to change { Message.exists?(msg.id) }.from(true).to(false)

        expect(response).to have_http_status(:no_content)
      end

      it "refuses to cancel a message that already dispatched" do
        msg = convo.messages.create!(user: rocco, direction: :outbound, body: "sent", state: :sent)

        delete :delete_message, params: { id: msg.id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(Message.exists?(msg.id)).to be(true)
      end

      it "won't touch another user's message" do
        other = create(:user)
        convo2 = other.conversations.create!(name: :Familiar, mode: :familiar)
        msg = convo2.messages.create!(user: other, direction: :outbound, body: "held", state: :queued)

        delete :delete_message, params: { id: msg.id }

        expect(response).to have_http_status(:not_found)
        expect(Message.exists?(msg.id)).to be(true)
      end
    end

    describe "Chelsea is familiar-only" do
      let(:chelsea) { create(:user, id: 58_128) }

      before { sign_in chelsea }

      it "refuses /mode switches and never dispatches a non-familiar conversation to the Mac" do
        convo = chelsea.conversations.create!(name: :Familiar, mode: :familiar)
        legacy = chelsea.conversations.create!(name: :Legacy, mode: :claude)
        expect(MacAgent).not_to receive(:deliver)

        post :create_message, params: { conversation_id: convo.id, body: "/mode bash" }
        post :create_message, params: { conversation_id: legacy.id, body: "hi" }

        expect(convo.reload.mode).to eq("familiar")
      end
    end

    describe "/familiar theme switch" do
      before { sign_in rocco }

      def familiar_convo
        rocco.conversations.create!(name: :Familiar, mode: :familiar, familiar_theme: "byte")
      end

      # Resetting the expression means the new pet never renders a face it lacks.
      it "swaps the pet theme, resets the expression and acks as a slash reply, without the Mac" do
        convo = rocco.conversations.create!(name: :Familiar, mode: :familiar, familiar_theme: "moss", familiar_expression: "wink")
        expect(MacAgent).not_to receive(:deliver)

        post :create_message, params: { conversation_id: convo.id, body: "/familiar suki" }

        expect(convo.reload.familiar_theme).to eq("suki")
        expect(convo.familiar_expression).to eq("neutral")
        ack = convo.messages.order(:id).last
        expect(ack.body).to include("Suki")
        expect(ack.metadata["source"]).to eq("slash")
      end

      it "leaves the theme alone but answers for an unknown theme, the same pet, or a non-familiar thread" do
        convo = familiar_convo
        claude = rocco.conversations.create!(name: :Legacy, mode: :claude)

        [[convo, "/familiar dragon"], [convo, "/familiar byte"], [claude, "/familiar suki"]].each do |thread, cmd|
          expect {
            post :create_message, params: { conversation_id: thread.id, body: cmd }
          }.to change { thread.messages.inbound.count }.by(1)
          expect(thread.reload.familiar_theme).to eq("byte"), cmd
        end
      end
    end

    # The wall picker (a kiosk or a hearth) sets which companion wears the thread
    # through a plain conversation PATCH, not the slash command — so a hearth's
    # chosen pet survives being reopened.
    describe "PATCH #update_conversation familiar_theme" do
      before { sign_in rocco }

      it "re-themes a familiar thread, resetting its expression, and ignores an unknown theme" do
        convo = rocco.conversations.create!(mode: :familiar, familiar_theme: "byte", familiar_expression: "wink")

        patch :update_conversation, params: { id: convo.id, familiar_theme: "moss" }
        expect(response).to have_http_status(:ok)
        expect(convo.reload.familiar_theme).to eq("moss")
        expect(convo.familiar_expression).to eq("neutral")

        patch :update_conversation, params: { id: convo.id, familiar_theme: "dragon" }
        expect(convo.reload.familiar_theme).to eq("moss")
      end
    end

    describe "POST #create_message" do
      before { sign_in rocco }

      it "persists the outbound message and returns wire JSON, echoing the client's local_id" do
        expect {
          post :create_message, params: { body: "hello there", local_id: "abc-123" }
        }.to change { rocco.messages.outbound.count }.by(1)

        expect(response).to have_http_status(:created)
        payload = JSON.parse(response.body)
        expect(payload).to include("body" => "hello there", "direction" => "outbound")
        expect(payload["metadata"]).to include("local_id" => "abc-123")
        expect(rocco.messages.outbound.last.metadata["local_id"]).to eq("abc-123")
      end

      it "rejects empty bodies" do
        post :create_message, params: { body: "   " }
        expect(response).to have_http_status(:bad_request)
      end
    end

    describe "POST #create_message with attachments" do
      before { sign_in rocco }

      let(:convo) { rocco.conversations.create!(name: :T, mode: :claude) }

      def signed_image(name: "photo.png")
        ActiveStorage::Blob.create_and_upload!(
          io:           StringIO.new("png-bytes"),
          filename:     name,
          content_type: "image/png",
        ).signed_id
      end

      it "attaches a pre-uploaded image to the outbound message" do
        sid = signed_image
        expect {
          post :create_message, params: { conversation_id: convo.id, body: "look", attachment_signed_ids: [sid] }
        }.to change { convo.messages.outbound.count }.by(1)

        expect(response).to have_http_status(:created)
        msg = convo.messages.outbound.last
        expect(msg.files.count).to eq(1)
        expect(msg.files.first.filename.to_s).to eq("photo.png")
        wire = JSON.parse(response.body)
        expect(wire["attachments"].size).to eq(1)
        expect(wire["attachments"].first).to include("content_type" => "image/png")
      end

      it "allows an image-only send with a blank body" do
        sid = signed_image
        post :create_message, params: { conversation_id: convo.id, body: "", attachment_signed_ids: [sid] }

        expect(response).to have_http_status(:created)
        expect(convo.messages.outbound.last.files.count).to eq(1)
      end

      it "silently drops a tampered signed id instead of erroring the send" do
        post :create_message, params: { conversation_id: convo.id, body: "hi", attachment_signed_ids: ["not-a-real-signed-id"] }

        expect(response).to have_http_status(:created)
        expect(convo.messages.outbound.last.files.count).to eq(0)
      end
    end

    describe "POST #uploads" do
      before { sign_in rocco }

      def image(type: "image/png", name: "chart.png", bytes: "pretend-png")
        Rack::Test::UploadedFile.new(StringIO.new(bytes), type, original_filename: name)
      end

      it "stores the image and returns a resolvable signed id" do
        post :uploads, params: { files: [image] }

        expect(response).to have_http_status(:created)
        att = JSON.parse(response.body)["attachments"].first
        expect(att["signed_id"]).to be_present
        expect(att).to include("content_type" => "image/png", "filename" => "chart.png")
        expect(ActiveStorage::Blob.find_signed(att["signed_id"])).to be_present
      end

      it "rejects a non-image file type" do
        post :uploads, params: { files: [image(type: "application/pdf", name: "doc.pdf")] }

        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "rejects an oversized image" do
        stub_const("Message::MAX_UPLOAD_BYTES", 1)

        post :uploads, params: { files: [image(bytes: "several-bytes")] }

        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "forbids a non-owner" do
        sign_in create(:user)
        post :uploads, params: { files: [image] }
        expect(response).to have_http_status(:forbidden)
      end

      it "transcodes a HEIC on the way in, since nothing downstream reads one" do
        png = ChunkyPNG::Image.new(4, 4, ChunkyPNG::Color::WHITE).to_blob
        post :uploads, params: {
          files: [Rack::Test::UploadedFile.new(StringIO.new(png), "image/heic", original_filename: "IMG_1.HEIC")],
        }

        expect(response).to have_http_status(:created)
        att = JSON.parse(response.body)["attachments"].first
        expect(att).to include("content_type" => "image/jpeg", "filename" => "IMG_1.jpg")
      end

      # A rejection partway through a batch used to leave the earlier files stored
      # with nothing to attach them to.
      it "stores nothing at all when one file in a batch is rejected" do
        expect {
          post :uploads, params: { files: [image, image(type: "application/pdf", name: "doc.pdf")] }
        }.not_to change(ActiveStorage::Blob, :count)

        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "refuses a batch bigger than MAX_FILES" do
        files = Array.new(ImageIntake::MAX_FILES + 1) { image }

        expect { post :uploads, params: { files: files } }.not_to change(ActiveStorage::Blob, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    describe "GET #csrf" do
      it "returns a fresh token for the owner" do
        sign_in rocco
        get :csrf
        expect(response).to be_successful
        expect(JSON.parse(response.body).keys).to include("token")
      end

      it "forbids everyone else" do
        sign_in create(:user)
        get :csrf
        expect(response).to have_http_status(:forbidden)
      end
    end

    describe "GET #messages" do
      before { sign_in rocco }

      it "returns the recent history in chronological order with has_more/oldest_id" do
        old_msg = rocco.messages.create!(body: "old", direction: :outbound, created_at: 1.hour.ago)
        new_msg = rocco.messages.create!(body: "new", direction: :inbound)

        get :messages

        body = JSON.parse(response.body)
        ids = body.fetch("messages").map { |m| m["id"] }
        expect(ids).to eq([old_msg.id, new_msg.id])
        expect(body["has_more"]).to eq(false)
        expect(body["oldest_id"]).to eq(old_msg.id)
      end

      it "paginates older messages via ?before= with has_more transitioning to false" do
        first  = rocco.messages.create!(body: "1", direction: :outbound, created_at: 3.hours.ago)
        second = rocco.messages.create!(body: "2", direction: :outbound, created_at: 2.hours.ago)
        third  = rocco.messages.create!(body: "3", direction: :outbound, created_at: 1.hour.ago)

        get :messages, params: { before: third.id, limit: 1 }
        body1 = JSON.parse(response.body)
        expect(body1["messages"].map { |m| m["id"] }).to eq([second.id])
        expect(body1["has_more"]).to eq(true)
        expect(body1["oldest_id"]).to eq(second.id)

        get :messages, params: { before: second.id, limit: 5 }
        body2 = JSON.parse(response.body)
        expect(body2["messages"].map { |m| m["id"] }).to eq([first.id])
        expect(body2["has_more"]).to eq(false)
      end

      # An invocation seed is a real row in the thread, persisted so the reply Familiar
      # sends has something to hang on, but never a bubble in the history.
      it "leaves the hidden invocation seeds out of the history" do
        said = rocco.messages.create!(body: "mine", direction: :outbound, created_at: 2.hours.ago)
        seed = rocco.messages.create!(
          body:       "[nothing was said to you - this fired on its own]",
          direction:  :outbound,
          created_at: 1.hour.ago,
          metadata:   { kind: :familiar_invocation, hidden: true },
        )

        get :messages

        ids = JSON.parse(response.body).fetch("messages").map { |m| m["id"] }
        expect(ids).to eq([said.id])
        expect(ids).not_to include(seed.id)
      end

      # `has_more` and `oldest_id` are answered from the same relation the page
      # comes out of, so a thread whose only older rows are seeds has to report
      # nothing older - otherwise the spinner promises a page that paints nothing.
      it "does not count them as older history still to come" do
        rocco.messages.create!(
          body:       "seed",
          direction:  :outbound,
          created_at: 3.hours.ago,
          metadata:   { hidden: true },
        )
        shown = rocco.messages.create!(body: "shown", direction: :outbound, created_at: 1.hour.ago)

        get :messages, params: { limit: 5 }

        body = JSON.parse(response.body)
        expect(body["messages"].map { |m| m["id"] }).to eq([shown.id])
        expect(body["has_more"]).to eq(false)
        expect(body["oldest_id"]).to eq(shown.id)
      end

      it "caps `limit` at MAX_LIMIT" do
        15.times { |i| rocco.messages.create!(body: "m#{i}", direction: :outbound) }
        # Ridiculous limit — should be silently capped, no error.
        get :messages, params: { limit: 100_000 }
        expect(response).to be_successful
        expect(JSON.parse(response.body)["messages"].size).to be <= FamiliarController::MAX_LIMIT
      end
    end

    describe "POST #create_conversation" do
      it "wears the companion picked, ignoring a fake one and leaving non-Familiar threads unthemed" do
        sign_in rocco

        [[{ mode: "familiar", familiar_theme: "suki" }, "familiar", "suki"],
         [{ mode: "familiar", familiar_theme: "gremlin" }, "familiar", "byte"],
         [{ mode: "bash", familiar_theme: "suki" }, "bash", "byte"]].each do |params, mode, theme|
          post :create_conversation, params: params

          convo = rocco.conversations.order(:id).last
          expect([convo.mode, convo.familiar_theme]).to eq([mode, theme]), params.to_s
        end
      end

      # "byte" is the column default, so choosing it on a non-Byte account looks
      # identical to choosing nothing to dirty-tracking. A familiar-only member is
      # pinned to Familiar whatever they post.
      it "falls back to the account's own pet, honours Byte on a non-Byte account, and pins Chelsea to Familiar" do
        chelsea = create(:user, id: 58_128)
        sign_in chelsea

        [[{ mode: "familiar" }, "familiar", "moss"],
         [{ mode: "familiar", familiar_theme: "byte" }, "familiar", "byte"],
         [{ mode: "bash" }, "familiar", nil]].each do |params, mode, theme|
          post :create_conversation, params: params

          convo = chelsea.conversations.order(:id).last
          expect(convo.mode).to eq(mode), params.to_s
          expect(convo.familiar_theme).to eq(theme) if theme
        end
      end
    end

    describe "POST #font_scale" do
      it "saves it, clamping an absurd value, and hands back what it settled on" do
        sign_in rocco

        post :font_scale, params: { scale: 140 }
        device = cookies[:familiar_device]
        expect(response.parsed_body["scale"]).to eq(140)
        expect(rocco.reload.familiar_font_scale(device)).to eq(140)

        post :font_scale, params: { scale: 9000 }
        expect(rocco.reload.familiar_font_scale(device)).to eq(User::FONT_SCALE_RANGE.max)
      end

      # A phone and a Mac want different sizes: each browser keeps its own,
      # and one that hasn't picked follows the account's.
      it "keeps the size to the device it was set on" do
        sign_in rocco
        rocco.update!(familiar_font_scale: 90)
        cookies[:familiar_device] = "mac"

        post :font_scale, params: { scale: 60 }

        rocco.reload
        expect(rocco.familiar_font_scale("mac")).to eq(60)
        expect(rocco.familiar_font_scale("phone")).to eq(90)
        expect(rocco.familiar_font_scale).to eq(90)
      end

      it "refuses someone who can't open Familiar" do
        sign_in create(:user)

        post :font_scale, params: { scale: 140 }

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "reacting to a message" do
    let(:user)  { User.me }
    let(:other) { create(:user) }
    let(:convo) { user.conversations.create!(name: "t", mode: :familiar) }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      sign_in user
    end

    def relay_message(owner: user, conversation: convo)
      conversation.messages.create!(
        user:         owner,
        direction:    :inbound,
        state:        :delivered,
        body:         "dinner's ready",
        metadata:     { "kind" => "familiar_relay", "source" => "relay" },
        delivered_at: Time.current,
      )
    end

    describe "POST #react_message" do
      it "records the reaction and hands back the list" do
        message = relay_message

        post :react_message, params: { id: message.id, emoji: "👍" }

        expect(response).to be_successful
        reactions = response.parsed_body["reactions"]
        expect(reactions.pluck("emoji")).to eq(["👍"])
        expect(reactions.first["user_id"]).to eq(user.id)
      end

      it "takes it back off on a second tap" do
        message = relay_message
        post :react_message, params: { id: message.id, emoji: "👍" }

        post :react_message, params: { id: message.id, emoji: "👍" }

        expect(response.parsed_body["reactions"]).to be_empty
      end

      # Any icon the picker can offer, not a fixed six. The row is most-recently
      # used, so reacting reorders it.
      it "takes anything the picker could have handed back, reordering the picker row" do
        message = relay_message

        post :react_message, params: { id: message.id, emoji: "🍕" }

        expect(response).to be_successful
        expect(Familiar::Reactions.of(message.reload).pluck("emoji")).to eq(["🍕"])
        recents = response.parsed_body["recents"]
        expect(recents.first).to eq("🍕")
        expect(recents.length).to eq(Familiar::Reactions::RECENT_LIMIT)
      end

      it "refuses free text the picker could never produce" do
        message = relay_message

        post :react_message, params: { id: message.id, emoji: "lol nice one" }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(Familiar::Reactions.of(message.reload)).to be_empty
      end

      # Anything in your own thread, not just what came from another person.
      it "takes one on something Familiar said" do
        message = convo.messages.create!(
          user: user, direction: :inbound, state: :delivered,
          body: "all set", metadata: { "kind" => "familiar_reply" }, delivered_at: Time.current
        )

        post :react_message, params: { id: message.id, emoji: "👍" }

        expect(response).to be_successful
        expect(Familiar::Reactions.of(message.reload).pluck("emoji")).to eq(["👍"])
      end

      # Owning the message is the whole gate. Reaching into someone else's thread
      # is not how a reaction crosses over — the relay's two copies are.
      it "refuses someone else's message" do
        theirs = relay_message(
          owner: other, conversation: other.conversations.create!(mode: :familiar),
        )

        post :react_message, params: { id: theirs.id, emoji: "👍" }

        expect(response).to have_http_status(:not_found)
        expect(Familiar::Reactions.of(theirs.reload)).to be_empty
      end
    end
  end

  # Reporting a bad reply from the message's own long-press menu. The line lands
  # on the Todo list as `#{id} [{body}] {description}`, which is the format asked
  # for and also, not coincidentally, one that survives ListItem.add.
  describe "replying to a message" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(name: "t", mode: :familiar) }

    # The suite runs Sidekiq inline, so a dispatched turn would make a real call.
    around { |example| Sidekiq::Testing.fake! { example.run } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      sign_in user
    end

    def said
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        body:      "Which calendar - Ours or Work?",
        metadata:  { "kind" => "familiar" },
      )
    end

    # The client sends the whole descriptor so its optimistic bubble can draw
    # the quote before any echo exists. Only the id is read off it; what gets
    # stored is the block the server builds for itself.
    it "reads the target off the metadata the offline queue carries" do
      target = said

      post :create_message, params: {
        conversation_id: convo.id,
        body:            "the second one",
        metadata:        { reply_to: { id: target.id, author: "whatever they like", excerpt: "..." } },
      }

      quote = convo.messages.order(:id).last.metadata["reply_to"]
      expect(quote).to include("id" => target.id, "excerpt" => "Which calendar - Ours or Work?")
      expect(quote["author"]).not_to eq("whatever they like")
    end

    it "takes a bare id too" do
      target = said

      post :create_message, params: { conversation_id: convo.id, body: "the second one", reply_to: target.id }

      expect(convo.messages.order(:id).last.metadata.dig("reply_to", "id")).to eq(target.id)
    end

    it "stores nothing when they replied to nothing" do
      post :create_message, params: { conversation_id: convo.id, body: "morning" }

      expect(convo.messages.order(:id).last.metadata).not_to have_key("reply_to")
    end
  end

  describe "reporting a message" do
    let(:rocco) { User.me }
    let(:convo) { rocco.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

    # speak_spec.rb builds a "TODO" list in a before(:context), which never rolls
    # back and so is visible to the whole suite run. Clear the field first so this
    # file owns the only match and isn't asserting against a leaked one.
    let!(:todo) {
      rocco.lists.ilike(name: "Todo").destroy_all
      List.create!(name: "Todo").tap { |l| UserList.create!(user: rocco, list: l, is_owner: true) }
    }

    def message(body)
      convo.messages.create!(user: rocco, direction: :inbound, state: :delivered, body: body)
    end

    def items = todo.reload.list_items.map(&:name)

    before do
      allow(MacAgent).to receive(:deliver).and_return(nil)
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(ActionCable.server).to receive(:broadcast)
      sign_in rocco
    end

    describe "POST #report_message" do
      it "files the id, the body and the description onto Todo" do
        msg = message("The plunge is at 4:45 AM.")

        post :report_message, params: { id: msg.id, description: "wrong timezone again" }

        expect(response).to be_successful
        expect(response.parsed_body["list"]).to eq("Todo")
        expect(items).to include("##{msg.id} [The plunge is at 4:45 AM.] wrong timezone again")
      end

      it "files without a description when the person left the box empty" do
        msg = message("Nope.")

        post :report_message, params: { id: msg.id, description: "" }

        expect(items).to include("##{msg.id} [Nope.]")
      end

      # The id has to lead. ListItem.add pulls a leading `[Section]` off the name
      # and files the row under it, so a line that opened with the quoted body
      # would have the body silently removed from what you see.
      it "keeps the quoted body out of the section-prefix position" do
        msg = message("Deploy finished successfully.")

        post :report_message, params: { id: msg.id, description: "it failed" }

        line = items.find { |n| n.include?("Deploy finished") }
        expect(line).to start_with("##{msg.id} [")
        expect(line).to include("Deploy finished successfully.")
      end

      it "truncates a long body but keeps the description whole" do
        msg = message("word " * 60)

        post :report_message, params: { id: msg.id, description: "rambling" }

        line = items.last
        expect(line).to end_with("rambling")
        expect(line).to include("...")
        expect(line.length).to be < 160
      end

      # A multi-line reply is the common case for a bad Familiar answer, and a list
      # item is one line.
      it "flattens newlines" do
        msg = message("Here you go:\n\n- one\n- two")

        post :report_message, params: { id: msg.id, description: "" }

        expect(items.last).to eq("##{msg.id} [Here you go: - one - two]")
      end

      # The body comes off the record, never off the client. The bubble's
      # data-full-body is editable by anything on the page.
      it "ignores a body supplied by the caller" do
        msg = message("what was actually said")

        post :report_message, params: { id: msg.id, description: "x", body: "what I claim was said" }

        expect(items.last).to include("what was actually said")
        expect(items.last).not_to include("what I claim was said")
      end

      it "refuses a message belonging to someone else" do
        other = create(:user)
        theirs = other.conversations.create!(mode: :familiar, last_message_at: Time.current)
        msg = theirs.messages.create!(user: other, direction: :inbound, state: :delivered, body: "hi")

        post :report_message, params: { id: msg.id, description: "x" }

        expect(response).to have_http_status(:not_found)
        expect(items).to be_empty
      end

      it "picks the oldest when more than one Todo list exists" do
        newer = List.create!(name: "TODO")
        UserList.create!(user: rocco, list: newer, is_owner: true)
        msg = message("hi")

        post :report_message, params: { id: msg.id, description: "x" }

        expect(items.last).to include("##{msg.id}")
        expect(newer.reload.list_items).to be_empty
      end

      it "says so rather than 500ing when there is no Todo list" do
        msg = message("hi")
        todo.destroy!

        post :report_message, params: { id: msg.id, description: "x" }

        expect(response).to have_http_status(:unprocessable_entity)
      end
    end
  end

  # `/today` — asking for the briefing by hand.
  describe "the today command" do
    let(:user)  { FactoryBot.create(:user, phone: "5550006000", role: :admin) }
    let!(:familiar) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }

    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before do
      allow(User).to receive(:me).and_return(user)
      user_id = user.id
      allow_any_instance_of(User).to receive(:me?) { |u| u.id == user_id }
      sign_in(user)
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(ActionCable.server).to receive(:broadcast)
    end

    def send_command(body, conversation: familiar)
      post(:create_message, params: { id: conversation.id, body: body })
    end

    def seeds(conversation = familiar)
      conversation.messages.where("metadata->>'familiar_action' = 'today'")
    end

    # The briefing IS the answer and opens with a greeting, so nothing of its own
    # goes above it; the seed comes back hidden for the client to drop.
    it "posts a hidden hand-run briefing seed the turn can answer, and nothing else", :aggregate_failures do
      expect { send_command("/today") }.to change { seeds.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(seeds.last.metadata).to have_key("briefing")
      expect(seeds.last.metadata["source"]).to eq("quick_action")
      expect(familiar.messages.where("metadata->>'kind' = 'system'")).to be_empty
      expect(familiar.messages.where(body: "/today")).to be_empty
      body = JSON.parse(response.body)
      expect(body["metadata"]["hidden"]).to be(true)
      expect(body["id"]).to eq(seeds.last.id)
    end

    # Someone typing this at 2am has already answered the question the sleep
    # guard exists to ask. The dispatcher accepts either prefix.
    it "runs even while Familiar is asleep, and answers to the period form" do
      allow(Familiar::SleepGuard).to receive(:sleeping?).and_return(true)

      expect { send_command(".today") }.to change { seeds.count }.by(1)
    end

    context "in a thread that isn't Familiar's" do
      let!(:claude) {
        user.conversations.create!(mode: :claude, name: "Claude", last_message_at: Time.current)
      }

      it "answers instead of briefing" do
        expect { send_command("/today", conversation: claude) }.not_to change { seeds(claude).count }

        expect(claude.messages.last.body).to be_present
      end
    end
  end
end
