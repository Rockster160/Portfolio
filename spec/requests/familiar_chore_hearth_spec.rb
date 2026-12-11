require "rails_helper"

# The chore hearth: the kiosk's surface with one group of chores on it instead
# of the ritual pad.
#
# It is addressed by CONVERSATION rather than by group, because the thread
# already decides the pet, the name, the palette and the voice - and because
# opening the same URL on a phone and on a tablet should be the same hearth.
# Which group it shows lives on the thread, so that follows too.
RSpec.describe "Familiar chore hearth", type: :request do
  let(:user) { User.me }
  let!(:thread) {
    user.conversations.create!(
      mode: :familiar, name: "Home", last_message_at: Time.current,
      metadata: { "hearth" => true },
    )
  }

  # The page lives on its own subdomain and the session cookie belongs to the
  # host it was issued on, so the host switch comes before the sign-in.
  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    host! "familiar.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  before { sign_in }

  def hearth_items
    JSON.parse(response.body[/data-hearth-items="([^"]*)"/, 1].to_s.gsub("&quot;", '"'))
  end
  # Back-compat alias for the chore-only assertions below.
  alias_method :hearth_chores, :hearth_items

  # One thing said to Familiar from the wall. It goes to the main Familiar thread of
  # whoever is signed in, never into the hearth's own thread, which on a shared
  # hearth belongs to somebody else.
  describe "the hearth's mic" do
    def mic
      Nokogiri::HTML5(response.body).at_css("[data-hearth-mic]")
    end

    it "talks to the viewer's own Familiar thread" do
      own = user.conversations.create!(mode: :familiar, name: "Mine", last_message_at: Time.current)

      get "/hearth/#{thread.id}"

      expect(mic["data-conversation-id"]).to eq(own.id.to_s)
      expect(response.body).to include("data-hearth-voice")
    end

    it "isn't there for someone with no Familiar thread to talk to" do
      user.conversations.where.not(id: thread.id).find_each { |c| c.update!(archived: true) }

      get "/hearth/#{thread.id}"

      expect(mic).to be_nil
    end
  end

  describe "GET /hearth/:conversation_id" do
    # Parsed the way a browser parses it: one stray closing tag in the owner's
    # settings once shut .familiar-app early and left the thread outside it. The
    # background-process strip belongs to the chat, not a hearth. A hearth has no
    # header, so it carries its own way back to the hearth index.
    it "renders the owner's hearth page: kiosk chrome without the pad, settings, chat and dreams", :aggregate_failures do
      housemate = create(:user, chore_household_id: user.chore_household_id)

      get "/hearth/#{thread.id}"

      body = response.body
      expect(response).to have_http_status(:ok)
      expect(body).to include('data-hearth="true"', "data-familiar-hearth", 'data-kiosk="true"')
      expect(body).not_to include("data-kiosk-pad", "data-familiar-processes")

      app = Nokogiri::HTML5(body).at_css(".familiar-app")
      expect(app.at_css("[data-familiar-thread]")).to be_present
      expect(app.at_css("[data-familiar-composer]")).to be_present
      expect(app.at_css("[data-hearth-list-dialog]")).to be_present

      expect(body).to include("data-hearth-dream", 'data-version-url="/familiar/version"')
      expect(body).to include("href=\"#{familiar_hearth_path}\"")
      expect(body).to include("data-hearth-settings", "data-hearth-rename-form", "data-hearth-share")
      expect(body).to include("data-url=\"#{conversation_path(thread)}\"")
      expect(body).to include("data-hearth-members-section", "value=\"#{housemate.id}\"")
      expect(body).to include("data-hearth-chat-toggle")
      expect(body).to include(">#{thread.id}##{BUILD_NUMBER}<")
    end

    it "carries chores from ANY of the thread's own groups, serialized for the first paint" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home", "Pets"]))
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Feed Whisper", tags: ["Pets"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Taxes", tags: ["Admin"], marked_due_at: Time.current)

      get "/hearth/#{thread.id}"

      expect(hearth_chores.pluck("name")).to contain_exactly("Vacuum", "Feed Whisper")
      expect(hearth_chores.find { |c| c["name"] == "Vacuum" }["tags"]).to eq(["Home"])
    end

    # Top-to-bottom by when they came due: today first, then the most recently
    # missed, oldest last. `marked_due_at` fixes each chore's effective due day.
    it "orders chores by due date, most recently due first" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      create(:chore, created_by_user: user, name: "Older", tags: ["Home"], marked_due_at: 3.days.ago)
      create(:chore, created_by_user: user, name: "Today", tags: ["Home"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Yesterday", tags: ["Home"], marked_due_at: 1.day.ago)

      get "/hearth/#{thread.id}"

      expect(hearth_chores.pluck("name")).to eq(["Today", "Yesterday", "Older"])
    end

    # Due-today chores keep the manual Grid order among themselves, so chores a
    # person grouped together stay together — the way they read on Today, where
    # the not-due chores between them drop out. Carryovers follow, by recency.
    it "keeps due-today chores in Grid order, with carryovers after them" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      create(:chore, created_by_user: user, name: "Alpha", tags: ["Home"], sort_order: 1, marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "MidCarry", tags: ["Home"], sort_order: 2, marked_due_at: 2.days.ago)
      create(:chore, created_by_user: user, name: "Zeta", tags: ["Home"], sort_order: 3, marked_due_at: Time.current)

      get "/hearth/#{thread.id}"

      expect(hearth_chores.pluck("name")).to eq(["Alpha", "Zeta", "MidCarry"])
    end

    # Computed fresh on every load, the way Today is: a hand reorder or a due
    # date moving shows on the very next fetch.
    it "follows a reorder and a due date change straight away" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      first = create(:chore, created_by_user: user, name: "First", tags: ["Home"], sort_order: 1, marked_due_at: Time.current)
      second = create(:chore, created_by_user: user, name: "Second", tags: ["Home"], sort_order: 2, marked_due_at: Time.current)
      older = create(:chore, created_by_user: user, name: "Older", tags: ["Home"], sort_order: 3, marked_due_at: 3.days.ago)
      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      first.update!(sort_order: 4)
      second.update!(sort_order: 0)
      older.update!(marked_due_at: Time.current)
      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      expect(response.parsed_body["items"].pluck("name")).to eq(["Second", "Older", "First"])
    end

    # A Dailies chore is an ordinary chore on a hearth: its schedule says whether
    # it shows and where, the same as any other.
    it "orders the owner's Dailies like any other chore" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      create(:chore, created_by_user: user, name: "Plain", tags: ["Home"], sort_order: 1, marked_due_at: Time.current)
      late = create(:chore, created_by_user: user, name: "Late", tags: ["Home"], sort_order: 2, marked_due_at: Time.current)
      early = create(:chore, created_by_user: user, name: "Early", tags: ["Home"], sort_order: 3, marked_due_at: Time.current)
      ChoreDaily.create!(user: user, chore: early, sort_order: 0)
      ChoreDaily.create!(user: user, chore: late, sort_order: 1)

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      expect(response.parsed_body["items"].pluck("name")).to eq(["Plain", "Late", "Early"])
    end

    it "leaves a Dailies chore that isn't due to its schedule" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      daily = create(:chore, created_by_user: user, name: "Daily", tags: ["Home"])
      ChoreDaily.create!(user: user, chore: daily, sort_order: 0)

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      item = response.parsed_body["items"].find { |i| i["name"] == "Daily" }
      expect(item.slice("today_visible", "pinned")).to eq("today_visible" => false)
    end

    # The hearth draws its pet's chore dreams the way the morning hot picks are
    # drawn, so a hot chore carries the weight that draw would give it.
    it "weights a hot chore the way the hot-pick draw does" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      hot = create(:chore, created_by_user: user, name: "Hot", tags: ["Home"], priority: :high, marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Cold", tags: ["Home"], marked_due_at: Time.current)
      ChoreHotPick.create!(day_key: ChoreDay.current(user), chore_id: hot.id, multiplier: 2.0)

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      by_name = response.parsed_body["items"].index_by { |item| item["name"] }
      expected = ChoreDailyResetWorker.new.selection_weights([hot], ChoreDay.current(user))[hot.id]
      expect(by_name["Hot"]["hot_weight"]).to eq(expected)
      expect(by_name["Hot"]["hot_weight"]).to be_positive
      expect(by_name["Cold"]).not_to have_key("hot_weight")
    end

    # A wall screen asks this after its socket comes back, and reloads itself
    # when a fresh page would carry a different version from its own.
    it "answers the version a fresh page would carry" do
      get "/familiar/version"

      expect(response.parsed_body["version"]).to eq(ShellVersion.current)
    end

    # A hearth set before groups went plural keeps watching what it did, read off
    # the old single `chore_tag` key until it is next changed.
    it "still honours a hearth pointed at a group the old way" do
      thread.update!(metadata: thread.metadata.merge("chore_tag" => "Home"))
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)

      get "/hearth/#{thread.id}"

      expect(hearth_chores.pluck("name")).to eq(["Vacuum"])
    end

    # An unpointed hearth shows NOTHING rather than everything. A screen filled
    # with every chore in the house would look deliberate and be wrong.
    it "loads nothing at all when the thread has no group yet" do
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)

      get "/hearth/#{thread.id}"

      expect(hearth_chores).to eq([])
    end

    it "redirects to the hearth index when the id isn't a hearth of the viewer's" do
      stranger = create(:user)
      theirs = stranger.conversations.create!(
        mode: :familiar, name: "Not yours", last_message_at: Time.current,
        metadata: { "hearth" => true },
      )

      get "/hearth/#{theirs.id}"

      expect(response).to redirect_to(familiar_hearth_path)
    end
  end

  # Discovery. The hearth is addressed by conversation, so the id has to come
  # from somewhere a person can see - the thread's own row in the drawer.
  describe "getting there" do
    it "offers a hearth row on the conversation menu" do
      get "/"

      expect(response.body).to include("data-familiar-menu-hearth")
    end
  end

  # A hearth shows one GROUP, and a group can hold chores (tick to complete) and
  # rituals (tapped to run) side by side. A ritual is stateless - it has no
  # occurrence to settle - so it carries only what a circle paints from, tagged
  # `kind: "ritual"` so the client knows not to draw a ring.
  def ritual!(name:, tag:, enabled: true, position: nil)
    user.rituals.create!(
      name:     name,
      tags:     Array(tag),
      enabled:  enabled,
      position: position,
      steps:    [Ritual.step(:log_event, { name: "ping" })],
    )
  end

  describe "rituals on the hearth" do
    before { thread.update!(metadata: thread.metadata.merge("chore_tag" => "Work")) }

    it "carries the group's rituals as stateless items, before its chores" do
      create(:chore, created_by_user: user, name: "Daily task", tags: ["Work"], marked_due_at: Time.current)
      ritual!(name: "Focus mode", tag: "Work")
      # Neither of these belongs on this hearth: one is another group, the other
      # is switched off.
      ritual!(name: "Away mode", tag: "Home")
      ritual!(name: "Break mode", tag: "Work", enabled: false)

      get "/hearth/#{thread.id}"

      # The one-press actions lead; the chores, which carry the day's state, follow.
      expect(hearth_items.pluck("kind")).to eq(["ritual", "chore"])
      ritual = hearth_items.first
      expect(ritual["name"]).to eq("Focus mode")
      expect(ritual["short_name"]).to eq("Focus mode")
      # No occurrence, so none of the chore state fields - the client reads the
      # kind and never looks for a ring to fill.
      expect(ritual).not_to have_key("progress_count")
      expect(ritual).not_to have_key("target_count")
    end

    it "serves the merged live set from GET /familiar/hearth/items for resync" do
      create(:chore, created_by_user: user, name: "Daily task", tags: ["Work"], marked_due_at: Time.current)
      ritual!(name: "Focus mode", tag: "Work")

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      expect(response).to have_http_status(:ok)
      kinds = response.parsed_body["items"].pluck("kind")
      expect(kinds).to eq(["ritual", "chore"])
    end

    it "404s the items endpoint on somebody else's thread" do
      theirs = create(:user).conversations.create!(mode: :familiar, last_message_at: Time.current)

      get "/familiar/hearth/items", params: { conversation_id: theirs.id }

      expect(response).to have_http_status(:not_found)
    end
  end

  # Credit buttons: custom hearth buttons that complete a chore crediting a chosen
  # household member — the "Dishes, by X" button beside "Dishes, by me".
  describe "credit buttons" do
    let!(:housemate) { create(:user, chore_household_id: user.chore_household_id) }
    let!(:chore) {
      create(
        :chore, created_by_user: user, name: "Dishes",
        chore_household_id: user.chore_household_id, show_on_today_view: :always
      )
    }

    def credit_button!(**attrs)
      ChoreCreditButton.create!({
        chore_household_id: user.chore_household_id,
        created_by_user:    user,
        chore:              chore,
        credit_user:        housemate,
        tags:               ["Shared"],
        label:              "Dishes, by mate",
        color:              "#6366F1",
      }.merge(attrs))
    end

    it "carries a group's credit buttons on the hearth set, tagged as credit" do
      thread.update!(metadata: thread.metadata.merge("chore_tag" => "Shared"))
      credit_button!

      get "/hearth/#{thread.id}"

      item = hearth_items.find { |i| i["kind"] == "credit" }
      expect(item).to be_present
      expect(item["short_name"]).to eq("Dishes, by mate")
      expect(item["color"]).to eq("#6366F1")
    end

    it "presses a button: credits the chosen member, recorded by the presser" do
      btn = credit_button!

      expect {
        post "/familiar/hearth/buttons/#{btn.id}/press"
      }.to change { ChoreCompletion.where(chore: chore, user: housemate).count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["credited"]).to eq(housemate.username)
      completion = ChoreCompletion.where(chore: chore, user: housemate).order(:id).last
      expect(completion.recorded_by_user_id).to eq(user.id)
    end

    # A hearth sends presses from its offline queue: one made without a
    # connection arrives late with the time it happened, and one whose answer
    # was lost arrives again with the same mutation id.
    it "credits a late press at the time it was pressed, and a replayed one once" do
      btn = credit_button!
      pressed = 2.hours.ago.change(usec: 0)
      press = -> {
        post "/familiar/hearth/buttons/#{btn.id}/press",
          params: { client_completed_at: pressed.iso8601, client_mutation_id: "m-credit-1" }
      }

      expect { press.call }.to change { ChoreCompletion.where(chore: chore, user: housemate).count }.by(1)
      expect { press.call }.not_to change(ChoreCompletion, :count)
      expect(ChoreCompletion.where(chore: chore, user: housemate).last.completed_at).to eq(pressed)
    end

    # The whole constraint: a hearth is only ever a hearth. Pressing a credit
    # button on one thread must not touch which Familiar is the person's primary.
    it "a press leaves the primary Familiar untouched" do
      # A hearth can't be primary, so the person's primary is a separate thread;
      # pressing a credit button on the hearth must not disturb it.
      primary = user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
      Conversation.pin_primary!(primary)
      before = Conversation.primary_for(user).id
      btn = credit_button!

      post "/familiar/hearth/buttons/#{btn.id}/press"

      expect(Conversation.primary_for(user).id).to eq(before)
    end

    it "lists its buttons for a group with the chore and member options" do
      credit_button!

      get "/familiar/hearth/buttons", params: { tags: "Shared" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["buttons"].pluck("label")).to eq(["Dishes, by mate"])
      expect(response.parsed_body["chores"].pluck("name")).to include("Dishes")
      expect(response.parsed_body["members"].pluck("id")).to include(housemate.id)
      # A new button credits the current user by default.
      expect(response.parsed_body["me"]).to eq(user.id)
    end

    it "creates, updates and deletes a button" do
      post "/familiar/hearth/buttons", params: {
        button: {
          tags_csv:       "Shared, Kitchen",
          label:          "Dishes, by me",
          color:          "#16A34A",
          chore_id:       chore.id,
          credit_user_id: user.id,
        },
      }
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["tags"]).to eq(["Shared", "Kitchen"])
      id = response.parsed_body["id"]

      patch "/familiar/hearth/buttons/#{id}", params: { button: { label: "Dishes — me" } }
      expect(response.parsed_body["label"]).to eq("Dishes — me")

      expect {
        delete "/familiar/hearth/buttons/#{id}"
      }.to change(ChoreCreditButton, :count).by(-1)
    end

    it "refuses a chore from another household" do
      stranger = create(:user)
      theirs = create(:chore, created_by_user: stranger, name: "Not ours")

      post "/familiar/hearth/buttons", params: {
        button: { tags_csv: "Shared", label: "nope", chore_id: theirs.id, credit_user_id: user.id },
      }

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "GET /familiar/hearth/tags" do
    it "unions the household's chore groups, the viewer's ritual groups and their feed groups, All first" do
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"])
      ritual!(name: "Focus mode", tag: "Work")
      Familiar::HearthFeedGroups.remember!(user, "Nursery")

      get "/familiar/hearth/tags"

      expect(response.parsed_body["tags"]).to eq(["All", "Home", "Nursery", "Work"])
    end
  end

  describe "PATCH /familiar/hearth/tag" do
    before { create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"]) }

    # The broadcast is what re-scopes other open copies of the hearth live.
    it "points the thread's hearth at a group and broadcasts the change" do
      expect(MonitorChannel).to receive(:broadcast_to).with(
        user, hash_including(data: hash_including(kind: :conversation)),
      )

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tag: "Home" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["chore_tags"]).to eq(["Home"])
      expect(thread.reload.chore_tags).to eq(["Home"])
    end

    it "points a hearth at several groups at once" do
      create(:chore, created_by_user: user, name: "Feed Whisper", tags: ["Pets"])

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tags: ["Home", "Pets"] }

      expect(response).to have_http_status(:ok)
      expect(thread.reload.chore_tags).to eq(["Home", "Pets"])
    end

    # A typo'd group is a hearth that is permanently empty with nothing to say
    # why, and one bad group fails the whole set.
    it "refuses a group the household doesn't use, alone or in a set, saying which it does" do
      create(:chore, created_by_user: user, name: "Feed Whisper", tags: ["Pets"])

      [{ tag: "Workshp" }, { tags: ["Home", "Workshp"] }].each do |params|
        patch "/familiar/hearth/tag", params: { conversation_id: thread.id, **params }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["tags"]).to eq(["All", "Home", "Pets"])
      end
      expect(thread.reload.chore_tags).to eq([])
    end

    # A group that holds only rituals is a real hearth, so it has to be settable
    # even though no chore wears the tag.
    it "accepts a group that only has rituals" do
      ritual!(name: "Focus mode", tag: "Focus")

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tag: "Focus" }

      expect(response).to have_http_status(:ok)
      expect(thread.reload.chore_tag).to eq("Focus")
    end

    it "clears it on a blank, which is how a hearth is unpointed" do
      thread.update!(metadata: thread.metadata.merge("chore_tag" => "Home"))

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tag: "" }

      expect(thread.reload.chore_tag).to be_nil
    end

    it "404s on somebody else's thread" do
      theirs = create(:user).conversations.create!(mode: :familiar, last_message_at: Time.current)

      patch "/familiar/hearth/tag", params: { conversation_id: theirs.id, tag: "Home" }

      expect(response).to have_http_status(:not_found)
      expect(theirs.reload.chore_tag).to be_nil
    end
  end

  # A search for what the hearth keeps off. Each top-level term hides on its own;
  # parentheses join terms into one.
  describe "hidden filter" do
    def hearth_names(filter)
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["All"], "hidden_chore_filter" => filter))
      get "/hearth/#{thread.id}"
      hearth_items.pluck("name")
    end

    let!(:housemate) { create(:user, username: "Housemate", chore_household_id: user.chore_household_id) }

    before do
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Puppy Fed", marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Brush Fae", tags: ["Pet"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Bathe Fae", marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Drink Water", marked_due_at: Time.current)
      create(
        :chore, created_by_user: user, name: "Her laundry", assigned_to_user: housemate,
        sharing_mode: :household, marked_due_at: Time.current
      )
    end

    it "hides a chore by name, even on an All hearth" do
      expect(hearth_names('"Puppy Fed"')).not_to include("Puppy Fed")
      expect(hearth_names('"Puppy Fed"')).to include("Vacuum")
    end

    it "reads plain words in a row as one name" do
      create(:chore, created_by_user: user, name: "Fed the fish", marked_due_at: Time.current)
      names = hearth_names("Puppy Fed group:home")

      expect(names).not_to include("Puppy Fed", "Vacuum")
      expect(names).to include("Fed the fish")
      expect(Chore.hearth_hidden_terms("Puppy Fed group:home NOT Drink Water")).to eq(
        ['"Puppy Fed"', "group:home", 'NOT "Drink Water"'],
      )
    end

    it "hides a whole group" do
      expect(hearth_names("group:home")).not_to include("Vacuum")
    end

    it "hides each term on its own, and a parenthesized one only where all of it matches" do
      names = hearth_names('(group:pet Fae) "Drink Water"')

      expect(names).not_to include("Brush Fae", "Drink Water")
      expect(names).to include("Bathe Fae", "Vacuum")
    end

    it "hides what is assigned to someone" do
      expect(hearth_names("assignee:Housemate")).not_to include("Her laundry")
    end

    it "saves the filter, and refuses one it can't read" do
      post "/familiar/hearth/hidden", params: { conversation_id: thread.id, filter: " group:home " }

      expect(response.parsed_body["hidden_filter"]).to eq("group:home")
      expect(thread.reload.hidden_chore_filter).to eq("group:home")

      post "/familiar/hearth/hidden", params: { conversation_id: thread.id, filter: "(" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(thread.reload.hidden_chore_filter).to eq("group:home")
    end
  end

  describe "chore dreams" do
    it "is on until the owner switches it off" do
      expect(thread.chore_dreams?).to be(true)

      post "/familiar/hearth/chore_dreams", params: { conversation_id: thread.id, on: false }

      expect(response.parsed_body["chore_dreams"]).to be(false)
      expect(thread.reload.chore_dreams?).to be(false)
      get "/hearth/#{thread.id}"
      expect(response.body).to include('data-hearth-chore-dreams="false"')
    end

    it "keeps a pace per hearth, and refuses a value it doesn't offer" do
      expect(thread.dream_pace).to eq(every: 30, blank: 25, rest: 0, quiet_from: nil, quiet_to: nil)

      post "/familiar/hearth/chore_dreams", params: {
        conversation_id: thread.id, every: 60, blank: 50, rest: 120, quiet_from: 21, quiet_to: 7,
      }

      expect(response.parsed_body["pace"]).to eq(
        "every" => 60, "blank" => 50, "rest" => 120, "quiet_from" => 21, "quiet_to" => 7,
      )

      post "/familiar/hearth/chore_dreams", params: { conversation_id: thread.id, rest: 7 }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(thread.reload.dream_pace[:rest]).to eq(120)

      post "/familiar/hearth/chore_dreams", params: { conversation_id: thread.id, quiet_from: "", quiet_to: "" }
      expect(thread.reload.dream_pace.values_at(:quiet_from, :quiet_to)).to eq([nil, nil])
    end

    it "shows the hearth's id beside the build" do
      get "/hearth/#{thread.id}"

      expect(response.body).to include(">#{thread.id}##{BUILD_NUMBER}<")
    end
  end

  # Like a Dailies list for one hearth: a pinned chore is on it whatever its
  # groups and schedule say, as an ordinary chore circle.
  describe "pinned chores" do
    it "shows a pinned chore outside the hearth's groups, not due, ahead of the rest" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      litter = create(:chore, created_by_user: user, name: "Litter", tags: ["Pets"])

      post "/familiar/hearth/pins", params: { conversation_id: thread.id, chore_ids: [litter.id] }
      expect(response.parsed_body["chore_ids"]).to eq([litter.id])

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      items = response.parsed_body["items"]
      expect(items.pluck("name")).to eq(["Litter", "Vacuum"])
      expect(items.first.slice("pinned", "today_visible", "kind")).to eq("pinned" => true, "today_visible" => false, "kind" => "chore")
    end

    it "shows a chore the groups also bring once, in its pinned place, in pinned order" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Home"]))
      vacuum = create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      dishes = create(:chore, created_by_user: user, name: "Dishes", tags: ["Home"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Mop", tags: ["Home"], marked_due_at: Time.current)
      thread.update!(pinned_chore_ids: [dishes.id, vacuum.id])

      get "/familiar/hearth/items", params: { conversation_id: thread.id }

      expect(response.parsed_body["items"].pluck("name")).to eq(["Dishes", "Vacuum", "Mop"])
    end

    it "shows pins on a hearth that watches no groups yet" do
      litter = create(:chore, created_by_user: user, name: "Litter", tags: ["Pets"])
      thread.update!(pinned_chore_ids: [litter.id])

      get "/hearth/#{thread.id}"

      expect(hearth_items.pluck("name")).to eq(["Litter"])
    end

    it "drops a chore the owner can't see rather than storing it" do
      stranger = create(:user)
      theirs = create(:chore, created_by_user: stranger, name: "Not yours")

      post "/familiar/hearth/pins", params: { conversation_id: thread.id, chore_ids: [theirs.id] }

      expect(response.parsed_body["chore_ids"]).to eq([])
      expect(thread.reload.pinned_chore_ids).to eq([])
    end
  end

  describe "reserved groups" do
    it "settles a group only a broadcast has been aimed at" do
      Familiar::HearthFeedGroups.remember!(user, "Nursery")

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tag: "Nursery" }

      expect(response).to have_http_status(:ok)
      expect(thread.reload.chore_tags).to eq(["Nursery"])
    end

    it "keeps a group the hearth already watches settable" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Nursery"]))

      patch "/familiar/hearth/tag", params: { conversation_id: thread.id, tags: ["Nursery", "All"] }

      expect(response).to have_http_status(:ok)
    end

    it "shows every chore for an All hearth, and no rituals or buttons" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["All"]))
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Taxes", tags: ["Admin"], marked_due_at: Time.current)
      create(:chore, created_by_user: user, name: "Untagged", tags: [], marked_due_at: Time.current)
      ritual!(name: "Focus mode", tag: "Work")

      get "/hearth/#{thread.id}"

      expect(hearth_items.pluck("kind").uniq).to eq(["chore"])
      expect(hearth_items.pluck("name")).to contain_exactly("Vacuum", "Taxes", "Untagged")
    end

    it "still brings a named group's rituals alongside All's chores" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["All", "Work"]))
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"], marked_due_at: Time.current)
      ritual!(name: "Focus mode", tag: "Work")

      get "/hearth/#{thread.id}"

      expect(hearth_items.pluck("kind")).to include("ritual")
      expect(hearth_items.select { |i| i["kind"] == "chore" }.pluck("name")).to include("Vacuum")
    end
  end

  describe "POST /familiar/chore_cheer" do
    let!(:chore) { create(:chore, created_by_user: user, name: "Vacuum", short_name: "Vacuum") }

    # The column is the one writer of the pet's face, and its broadcast repaints
    # every open screen, so the cheer moves it rather than handing back a mood.
    it "answers with a line naming the chore and wears the face" do
      thread.update_columns(familiar_theme: "kumoko", familiar_expression: "neutral")

      post "/familiar/chore_cheer", params: { conversation_id: thread.id, chore_id: chore.id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["say"]).to include("Vacuum")
      expect(response.parsed_body["mood"]).to be_present
      expect(thread.reload.familiar_expression).to eq(response.parsed_body["mood"])
    end

    # The waking line has no chore behind it at all, so it must not need one.
    it "says something on waking with no chore to name" do
      post "/familiar/chore_cheer", params: { conversation_id: thread.id, kind: "wake" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["say"]).to be_present
      expect(response.parsed_body["say"]).not_to include("%")
    end

    it "404s on somebody else's thread" do
      theirs = create(:user).conversations.create!(mode: :familiar, last_message_at: Time.current)

      post "/familiar/chore_cheer", params: { conversation_id: theirs.id, chore_id: chore.id }

      expect(response).to have_http_status(:not_found)
    end
  end

  # Spell buttons — a hearth button that RUNS a spell on a press (the Whisper
  # fed/quiet/nap/gone controls), beside the chores and credit buttons.
  describe "spell buttons" do
    let(:spell) {
      Spell.create!(user: user, name: "Whisper Fed", attunement: "monitor::whisper-btn-fed", code: "// noop", enabled: true)
    }
    let!(:button) {
      HearthSpellButton.create!(user: user, spell: spell, label: "Fed", icon: "🍖", color: "#8B5E34", tags: ["Whisper"])
    }

    it "sits on a hearth watching its group, carrying its icon and the tile its spell answers on" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Whisper"]))

      get "/hearth/#{thread.id}"

      item = hearth_items.find { |i| i["kind"] == "spell" }
      expect(item).to include("name" => "Fed", "icon" => "🍖", "icon_kind" => "emoji", "monitor" => "whisper-btn-fed")
    end

    it "has no tile when its spell isn't a monitor" do
      spell.update!(attunement: "incant:fed")

      expect(button.reload.hearth_item[:monitor]).to be_nil
    end

    it "runs its spell with execute:true as the spell's owner on a press" do
      allow(Arcana::Casting).to receive(:async_call)

      post "/familiar/hearth/spells/#{button.id}/press"

      expect(response).to have_http_status(:ok)
      expect(Arcana::Casting).to have_received(:async_call).with(
        user, spell.code, { "execute" => true }, hash_including(spell: spell, auth: :cast, auth_id: user.id)
      )
    end

    it "tells the spell which hearth it was pressed on" do
      allow(Arcana::Casting).to receive(:async_call)

      post "/familiar/hearth/spells/#{button.id}/press", params: { conversation_id: thread.id }

      expect(Arcana::Casting).to have_received(:async_call).with(
        user, spell.code, { "execute" => true, "hearth_id" => thread.id }, anything
      )
    end

    describe "managing them" do
      before {
        thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Whisper"]))
        allow(MonitorChannel).to receive(:broadcast_to)
      }

      it "lists a group's buttons and the spells one can run, leaving out sigils" do
        Spell.create!(user: user, name: "Ask a thing", attunement: "sigil(name:String)", code: "// noop")

        get "/familiar/hearth/spell_buttons", params: { tags: "Whisper" }

        body = response.parsed_body
        expect(body["buttons"].pluck("label")).to eq(["Fed"])
        expect(body["buttons"].first).to include("spell_name" => "Whisper Fed", "monitor" => "whisper-btn-fed")
        expect(body["spells"].pluck("name")).to include("Whisper Fed")
        expect(body["spells"].pluck("name")).not_to include("Ask a thing")
      end

      it "makes one from a spell, named after it until given a name, and answers with its circle" do
        other = Spell.create!(user: user, name: "Quiet mode", attunement: "monitor::whisper-btn-quiet", code: "// noop")

        post "/familiar/hearth/spell_buttons",
          params: { conversation_id: thread.id, button: { spell_id: other.id, label: "", icon: "🤫", tags_csv: "Whisper" } },
          as:     :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body.dig("button", "label")).to eq("Quiet mode")
        expect(body["item"]).to include("kind" => "spell", "short_name" => "Quiet mode", "monitor" => "whisper-btn-quiet")
        expect(MonitorChannel).to have_received(:broadcast_to).with(
          user, hash_including(data: hash_including(kind: :conversation)),
        )
      end

      it "won't attach a spell the person can't run" do
        theirs = Spell.create!(user: create(:user), name: "Theirs", attunement: "incant:x", code: "// noop")

        post "/familiar/hearth/spell_buttons", params: { button: { spell_id: theirs.id, tags_csv: "Whisper" } }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "changes and removes one" do
        patch "/familiar/hearth/spell_buttons/#{button.id}", params: { button: { label: "Fed her", color: "#000000" } }, as: :json
        expect(button.reload).to have_attributes(label: "Fed her", color: "#000000", spell_id: spell.id)

        delete "/familiar/hearth/spell_buttons/#{button.id}"
        expect(response).to have_http_status(:no_content)
        expect(HearthSpellButton.exists?(button.id)).to be(false)
      end

      it "takes the order they were dragged into, and moves nobody else's" do
        second = HearthSpellButton.create!(user: user, spell: spell, label: "Quiet", tags: ["Whisper"])
        theirs = create(:user)
        their_spell = Spell.create!(user: theirs, name: "T", attunement: "incant:x", code: "// noop")
        their_button = HearthSpellButton.create!(user: theirs, spell: their_spell, label: "X", tags: ["Whisper"])

        post "/familiar/hearth/spell_buttons/order", params: { ids: [second.id, their_button.id, button.id] }, as: :json

        expect(response).to have_http_status(:no_content)
        expect(HearthSpellButton.for_hearth(["Whisper"]).where(user: user).map(&:label)).to eq(["Quiet", "Fed"])
        expect(their_button.reload.sort_order).to be_nil
      end

      it "draws a household upload as its picture" do
        icon = HouseholdIcon.create!(
          chore_household: user.chore_household, uploaded_by_user: user, name: "Door",
          image_data: "data:image/png;base64,iVBORw0KGgo=",
        )
        button.update!(icon: "hicon:#{icon.id}")

        expect(button.hearth_item).to include(icon: icon.image_data, icon_kind: :image)
      end
    end

    it "404s pressing someone else's button" do
      theirs = create(:user)
      their_spell = Spell.create!(user: theirs, name: "T", attunement: "incant:x", code: "// noop")
      their_button = HearthSpellButton.create!(user: theirs, spell: their_spell, label: "X", tags: ["Whisper"])

      post "/familiar/hearth/spells/#{their_button.id}/press"

      expect(response).to have_http_status(:not_found)
    end
  end

  # A hearth's wall shows only the timers attached to it.
  describe "GET /familiar/timers?hearth_id=" do
    around { |example| Sidekiq::Testing.fake! { example.run } }
    before { allow(MonitorChannel).to receive(:broadcast_to) }

    it "returns only that hearth's timers, while the chat still gets them all" do
      chat = user.conversations.create!(mode: :familiar, last_message_at: Time.current)
      mine = Familiar::Timers.create!(user: user, seconds: 300, label: "Hearth one", conversation: thread)
      Familiar::Timers.create!(user: user, seconds: 300, label: "Chat one", conversation: chat)

      get "/familiar/timers", params: { hearth_id: thread.id }
      expect(response.parsed_body["timers"].pluck("id")).to eq([mine.id])

      get "/familiar/timers"
      expect(response.parsed_body["timers"].size).to eq(2)
    end
  end

  # A hearth installs under its own pet and reopens to itself.
  describe "GET /hearth/:id/manifest.webmanifest" do
    it "installs under its pet's name and icon, and starts at this hearth" do
      thread.update!(name: "Desk", familiar_theme: "bloom")

      get "/hearth/#{thread.id}/manifest.webmanifest", params: { key: thread.signed_id(purpose: :hearth_manifest) }

      expect(response).to have_http_status(:ok)
      manifest = JSON.parse(response.body)
      expect(manifest["name"]).to eq(Familiar::Themes.name_for("bloom"))
      expect(manifest["start_url"]).to eq("/hearth/#{thread.id}?source=pwa")
      expect(manifest["icons"].first["src"]).to eq("/bloom_favicon/web-app-manifest-192x192.png")
    end

    # A browser asks for the manifest with no cookies at all.
    it "loads without a session from the link the page carries, and not without its key" do
      get "/hearth/#{thread.id}"
      href = CGI.unescapeHTML(response.body[/<link rel="manifest" href="([^"]+)"/, 1])
      reset!
      host! "familiar.example.com"

      get href
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/manifest+json")

      get "/hearth/#{thread.id}/manifest.webmanifest"
      expect(response).to have_http_status(:not_found)
    end

    it "titles the tab after the hearth, and names the install after its pet", :aggregate_failures do
      thread.update!(name: "Desk", familiar_theme: "bloom")

      get "/hearth/#{thread.id}"

      pet = Familiar::Themes.name_for("bloom")
      expect(response.body).to include("<title>Desk</title>")
      expect(response.body).to include(%(<meta name="apple-mobile-web-app-title" content="#{pet}">))
    end
  end

  # A standing omen on the hearth's group that names the face its pet holds.
  def gate_omen!
    Omen.create!(
      user: user, conversation: thread, key: "laundry_gate", body: "The gate is open",
      raised_at: Time.current, last_raised_at: Time.current,
      metadata: { "groups" => ["Laundry"], "expression" => "pounce" },
    )
  end

  # The gallery of hearths. Each card wears the face its hearth's pet is wearing,
  # and is only a way in: naming and sharing a hearth are done on the hearth.
  describe "GET /hearth (index)" do
    it "carries the data its face-swap reads and no management controls" do
      thread.update!(name: "Desk", familiar_theme: "bloom")

      get familiar_hearth_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("data-hearth-index")
      expect(response.body).to include("data-familiar-themes")
      expect(response.body).to include("data-conversation-id=\"#{thread.id}\"")
      expect(response.body).not_to include("data-hearth-rename")
      expect(response.body).not_to include("data-hearth-share")
    end

    it "paints the face the hearth is holding over its mood" do
      thread.update!(
        familiar_theme: "bloom", familiar_expression: "neutral",
        metadata: thread.metadata.merge("chore_tags" => ["Laundry"]),
      )
      gate_omen!

      get familiar_hearth_path

      expect(response.body).to include('data-held-expression="pounce"')
      expect(response.body).to include("face_pounce")
    end
  end

  describe "hearth settings on the hearth" do
    it "opens holding the face a standing omen names" do
      thread.update!(familiar_theme: "bloom", metadata: thread.metadata.merge("chore_tags" => ["Laundry"]))
      gate_omen!

      get "/hearth/#{thread.id}"

      expect(response.body).to include('data-familiar-expression="pounce"')
    end
  end

  # Shared hearths: a hearth its owner has opened to the household. A member can
  # open it and act on it - their tap crediting them, the work running with the
  # owner's reach - but it stays the owner's to manage, and an unshared hearth is
  # nobody else's business.
  describe "sharing with the household" do
    let!(:housemate) { create(:user, chore_household_id: user.chore_household_id) }

    # Familiar access is a separate, id-based gate (me/Chelsea/Eve) from household
    # membership; the people who actually share hearths all have it. Granting it
    # here keeps these examples about sharing rather than that gate.
    before { allow_any_instance_of(User).to receive(:familiar_access?).and_return(true) }

    # The file-level `before` already signed the owner in, and you can't log in
    # over a live session (unauthorize_user blocks it), so drop it first.
    def sign_in_as(account)
      delete logout_path
      account.update!(password: "password123", password_confirmation: "password123")
      host! "familiar.example.com"
      post login_path, params: { user: { username: account.username, password: "password123" } }
    end

    it "lets a housemate open a shared hearth" do
      thread.update!(metadata: thread.metadata.merge("shared" => true))
      sign_in_as(housemate)

      get "/hearth/#{thread.id}"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-hearth="true"')
    end

    it "keeps a housemate out of an unshared hearth" do
      sign_in_as(housemate)

      get "/hearth/#{thread.id}"

      expect(response).to redirect_to(familiar_hearth_path)
    end

    it "lists a shared hearth on a housemate's index, not an unshared one" do
      shared = user.conversations.create!(
        mode: :familiar, name: "Kitchen", last_message_at: Time.current,
        metadata: { "hearth" => true, "shared" => true },
      )
      sign_in_as(housemate)

      get familiar_hearth_path

      expect(response.body).to include("data-conversation-id=\"#{shared.id}\"")
      expect(response.body).not_to include("data-conversation-id=\"#{thread.id}\"")
    end

    # The chat runs as the owner, and a message from anyone else would land in
    # their own thread, so the hearth's chat is the owner's alone.
    it "gives a housemate no chat on a shared hearth, since it runs as the owner" do
      thread.update!(metadata: thread.metadata.merge("shared" => true))

      sign_in_as(housemate)
      get "/hearth/#{thread.id}"
      expect(response.body).not_to include("data-hearth-chat-toggle")
    end

    it "shows the OWNER's content on a shared hearth, whoever opens it" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Whisper"], "shared" => true))
      spell = Spell.create!(user: user, name: "Fed", attunement: "monitor::x", code: "// noop", enabled: true)
      HearthSpellButton.create!(user: user, spell: spell, label: "Fed", tags: ["Whisper"])
      sign_in_as(housemate)

      get "/hearth/#{thread.id}"

      expect(hearth_items.find { |i| i["kind"] == "spell" }&.dig("name")).to eq("Fed")
    end

    it "runs a shared hearth's spell button as the owner, crediting the presser" do
      thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Whisper"], "shared" => true))
      spell = Spell.create!(user: user, name: "Fed", attunement: "monitor::x", code: "// noop", enabled: true)
      button = HearthSpellButton.create!(user: user, spell: spell, label: "Fed", tags: ["Whisper"])
      sign_in_as(housemate)
      allow(Arcana::Casting).to receive(:async_call)

      post "/familiar/hearth/spells/#{button.id}/press"

      expect(response).to have_http_status(:ok)
      expect(Arcana::Casting).to have_received(:async_call).with(
        user, spell.code, { "execute" => true },
        hash_including(spell: spell, auth: :cast, auth_id: housemate.id)
      )
    end

    it "lets only the owner toggle sharing" do
      post "/familiar/hearth/shared", params: { conversation_id: thread.id, shared: true }
      expect(response).to have_http_status(:ok)
      expect(thread.reload.shared?).to be(true)

      sign_in_as(housemate)
      post "/familiar/hearth/shared", params: { conversation_id: thread.id, shared: false }
      expect(response).to have_http_status(:not_found)
      expect(thread.reload.shared?).to be(true)
    end
  end

  # Whose chores a hearth shows. The default is the owner's own; a hearth can be
  # set to show chosen members' chores instead — "the general household chores
  # and the ones assigned to Chelsea, not mine" — reaching past what the owner
  # would normally see.
  describe "whose chores a hearth shows" do
    let!(:housemate) { create(:user, chore_household_id: user.chore_household_id) }

    before { thread.update!(metadata: thread.metadata.merge("chore_tags" => ["Chores"])) }

    def chore_for(assignee, name, **attrs)
      create(
        :chore, created_by_user: user, chore_household_id: user.chore_household_id,
        name: name, tags: ["Chores"], marked_due_at: Time.current,
        assigned_to_user: assignee, **attrs
      )
    end

    def hearth_chore_names
      get "/hearth/#{thread.id}"
      hearth_items.select { |i| i["kind"] == "chore" }.pluck("name")
    end

    it "defaults to the owner's own, not a housemate's" do
      chore_for(user, "Mine")
      chore_for(housemate, "Theirs", sharing_mode: :personal)

      names = hearth_chore_names
      expect(names).to include("Mine")
      expect(names).not_to include("Theirs")
    end

    it "can show a housemate's chores and the general ones, not your own" do
      thread.update!(metadata: thread.metadata.merge("hearth_members" => [housemate.id]))
      chore_for(user, "Mine")
      chore_for(housemate, "Theirs", sharing_mode: :personal)
      create(
        :chore, created_by_user: user, chore_household_id: user.chore_household_id,
        name: "General", tags: ["Chores"], marked_due_at: Time.current
      )

      names = hearth_chore_names
      expect(names).to include("Theirs") # the housemate's, though it's personal
      expect(names).to include("General") # unassigned, shown whoever the hearth is for
      expect(names).not_to include("Mine") # the owner's own, dropped
    end

  end

  # A hearth in a shared room can't know who pressed it, so a press there is done
  # by nobody yet and the hearth's owner is asked who it was.
  describe "asking who did it" do
    let(:household) { user.chore_household }
    let!(:housemate) {
      create(:user, username: "Mate").tap { |u| ChoreHouseholdMembership.create!(chore_household: household, user: u) }
    }
    let!(:chore) {
      create(:chore, created_by_user: user, name: "Dishes", chore_household: household, show_on_today_view: :always)
    }
    let(:pressed_at) { 2.hours.ago.change(sec: 42, usec: 0) }

    before do
      ChoreHouseholdMembership.find_or_create_by!(chore_household: household, user: user)
      allow(Familiar::SummonsDelivery).to receive(:post!)
      summonses.delete_all
    end

    # A fresh query each time: `user` is memoized process-wide, and its
    # association would answer from what it loaded first.
    def summonses = Summons.where(user_id: user.id)

    def ask_who!(on = true)
      thread.update!(metadata: thread.metadata.merge("ask_who" => on))
    end

    def set_doer!(person)
      thread.update!(metadata: thread.metadata.merge("ask_who" => false, "doer_id" => person.id))
    end

    def press!
      post "/chores/items/#{chore.id}/completion", params: {
        client_completed_at: pressed_at.iso8601, hearth_id: thread.id,
      }
    end

    it "is chosen from the popup" do
      post "/familiar/hearth/doer", params: { conversation_id: thread.id, doer: "ask" }

      expect(thread.reload).to be_asks_who
      get "/hearth/#{thread.id}"
      expect(response.body).to include(%(<option value="ask" selected>))
    end

    it "credits whoever is signed in on a hearth that doesn't ask" do
      ask_who!(false)
      press!

      expect(chore.chore_completions.sole).to have_attributes(user_id: user.id, anonymous: false)
      expect(summonses).to be_empty
    end

    it "marks it done by nobody, at the time it was pressed, and asks the owner" do
      ask_who!
      press!

      expect(response).to have_http_status(:created), response.body
      stand_in = chore.chore_completions.sole
      expect(stand_in).to have_attributes(anonymous: true, skipped_reason: ChoreWhoDidIt::WAITING)
      expect(stand_in.completed_at).to eq(pressed_at)
      summons = summonses.sole
      expect(summons.params).to include("chore_id" => chore.id, "completion_id" => stand_in.id)
      expect(Familiar::SummonsDelivery).to have_received(:post!).with(user, summons)
    end

    it "offers the chore's assignee first" do
      chore.update!(assigned_to_user: housemate, sharing_mode: :household)
      ask_who!
      press!

      who = summonses.sole.options.find { |o| o["question"] == ChoreWhoDidIt::WHO_QUESTION }
      expect(who["default"]).to eq("Mate")
    end

    it "credits the person named, at the second it was pressed" do
      ask_who!
      press!
      summons = summonses.sole
      when_value = summons.options.find { |o| o["question"] == ChoreWhoDidIt::WHEN_QUESTION }["default"]

      summons.update!(response: { ChoreWhoDidIt::WHO_QUESTION => "Mate", ChoreWhoDidIt::WHEN_QUESTION => when_value })
      ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))

      done = chore.chore_completions.sole
      expect(done).to have_attributes(user_id: housemate.id, anonymous: false)
      expect(done.completed_at).to eq(pressed_at)
    end

    describe "a hearth set to the person who uses it" do
      it "is chosen from the popup, and only from the household" do
        post "/familiar/hearth/doer", params: { conversation_id: thread.id, doer: housemate.id }
        expect(thread.reload.doer).to eq(housemate)
        expect(thread).not_to be_asks_who

        post "/familiar/hearth/doer", params: { conversation_id: thread.id, doer: create(:user).id }
        expect(response).to have_http_status(:unprocessable_entity)

        post "/familiar/hearth/doer", params: { conversation_id: thread.id, doer: "" }
        expect(thread.reload.doer).to be_nil
      end

      it "credits them, recorded by whoever's signed in" do
        set_doer!(housemate)
        press!

        expect(chore.chore_completions.sole).to have_attributes(
          user_id: housemate.id, recorded_by_user_id: user.id, anonymous: false,
        )
        expect(summonses).to be_empty
      end

      it "takes their press back" do
        set_doer!(housemate)
        press!

        delete "/chores/items/#{chore.id}/completion", params: { hearth_id: thread.id }

        expect(response).to have_http_status(:ok)
        expect(chore.chore_completions).to be_empty
      end
    end

    it "takes the press back, and the question with it" do
      ask_who!
      press!

      delete "/chores/items/#{chore.id}/completion", params: { hearth_id: thread.id }

      expect(response).to have_http_status(:ok)
      expect(chore.chore_completions).to be_empty
      expect(summonses).to be_empty
    end

    describe "a button for whoever did it" do
      let!(:button) {
        ChoreCreditButton.create!(
          chore_household: household, created_by_user: user, chore: chore, label: "Dishes", tags: ["Home"],
        )
      }

      def press_button! = post "/familiar/hearth/buttons/#{button.id}/press", params: { hearth_id: thread.id }

      it "marks it done by nobody and asks the owner, on a hearth that asks" do
        ask_who!
        press_button!

        expect(response).to have_http_status(:ok), response.body
        stand_in = chore.chore_completions.sole
        expect(stand_in).to have_attributes(anonymous: true, skipped_reason: ChoreWhoDidIt::WAITING)
        expect(summonses.sole.params).to include("completion_id" => stand_in.id)
      end

      it "credits whoever pressed it, on a hearth that doesn't" do
        ask_who!(false)
        press_button!

        expect(chore.chore_completions.sole).to have_attributes(user_id: user.id, anonymous: false)
        expect(summonses).to be_empty
      end

      it "credits the person who uses the hearth, on a hearth set to them" do
        set_doer!(housemate)
        press_button!

        expect(chore.chore_completions.sole).to have_attributes(user_id: housemate.id, recorded_by_user_id: user.id)
      end

      it "still credits its own person when it names one" do
        button.update!(credit_user: housemate)
        ask_who!
        press_button!

        expect(chore.chore_completions.sole).to have_attributes(user_id: housemate.id, anonymous: false)
        expect(summonses).to be_empty
      end
    end
  end
end
