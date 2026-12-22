require "rails_helper"

RSpec.describe "Chores", type: :request do
  let(:user) { create(:user) }

  before { sign_in(user) }

  it "GET /chores renders the data-free shell + serves chores via /chores/sync" do
    create(:chore, created_by_user: user, name: "Brush Teeth", reward_pebbles: 1)
    # The shell itself is intentionally data-free — no inline chores JSON,
    # no per-request balance/lookahead/daily_ids. The client hydrates
    # from localStorage and /chores/sync. So assert the shell rendered
    # AND that the sync endpoint carries the chore.
    get chores_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-active-view="grid"')
    expect(response.body).to include('<meta name="chores-shell" content="ok">')
    expect(response.body).not_to include("chores-bootstrap") # no inline data
    # The head button's mark-due is one-way: it asks first, then writes the Due
    # Date and nothing else, from markup the page script hooks onto by name.
    expect(response.body).to include("data-mark-due-modal", "data-mark-due-form")

    get "/chores/sync", headers: { "Accept" => "application/json" }
    body = JSON.parse(response.body)
    payload = body["chores"].find { |c| c["name"] == "Brush Teeth" }
    expect(payload).to be_present
    expect(payload["reward_pebbles"]).to eq(1)
  end

  # Every view is a JS-hydrated data-free shell: the goal name arrives via
  # /chores/balance_data, history entries via /chores/history.json. The header
  # pill (today_earnings) uses [data-balance]; the lifetime card must not.
  it "renders the today, balance and history views as data-free shells", :aggregate_failures do
    create(:chore_goal, user: user, name: "Lego Set", target_value: 500)
    chore = create(:chore, created_by_user: user, name: "Vacuum", reward_pebbles: 5)
    create(:chore_completion, chore: chore, user: user, paid_pebbles: 5, day_key: ChoreDay.current(user))

    get chores_today_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-active-view="today"', '<meta name="chores-shell" content="ok">')

    get chores_balance_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-active-view="balance"', "data-goals-cards", "data-lifetime-balance")
    expect(response.body).not_to include("Lego Set")
    expect(response.body).not_to match(/balance-amount.*data-balance[^-]/)

    get chores_history_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("data-history-list", "data-pending-section")
    expect(response.body).not_to include(">Vacuum<")
  end

  it "GET /chores/balance_data returns the goal + streak-bonus HTML fragments" do
    create(:chore_goal, user: user, name: "Lego Set", target_value: 500)
    get chores_balance_data_path, headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["goals_count"]).to eq(1)
    expect(body["goals_html"]).to include("Lego Set")
    expect(body).to have_key("streak_bonuses_html")
    expect(body).to have_key("transfer_recipients")
  end

  describe "history icon resolution" do
    let(:household) {
      ChoreHousehold.create!(name: "Home", owner_user: user).tap { |h|
        user.update!(chore_household_id: h.id)
      }
    }
    let(:tiny_png_url) {
      "data:image/png;base64," \
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
    }

    it "resolves hicon:<id> refs to data URLs in history JSON (never emits the raw ref)" do
      household # touch to create
      icon = HouseholdIcon.create!(
        chore_household: household, uploaded_by_user: user,
        name: "Cat", keywords: "", image_data: tiny_png_url,
      )
      chore = create(:chore, created_by_user: user, name: "Feed Cat",
                             reward_pebbles: 1, icon: "hicon:#{icon.id}")
      create(:chore_completion, chore: chore, user: user, paid_pebbles: 1)

      get "/chores/history.json"
      entry = response.parsed_body["entries"].find { |e| e["kind"] == "completion" }
      expect(entry).to be_present
      # The `icon` field goes straight into <img src>, so it MUST be
      # the resolved data URL — never the raw `hicon:<id>` reference.
      expect(entry["chore"]["icon"]).to eq(tiny_png_url)
      expect(entry["chore"]["icon"]).not_to start_with("hicon:")
      expect(entry["chore"]["icon_kind"]).to eq("image")

      # Same guarantee for the per-chore history modal endpoint.
      get "/chores/items/#{chore.id}/history"
      body = response.parsed_body
      expect(body["chore"]["icon"]).to eq(tiny_png_url)
      expect(body["chore"]["icon"]).not_to start_with("hicon:")

      # And the Balance-page Recent History widget.
      get chores_recent_history_path
      recent = response.parsed_body["entries"].find { |e| e["kind"] == "completion" }
      expect(recent["chore"]["icon"]).to eq(tiny_png_url)
    end
  end

  describe "streak bonuses CRUD" do
    let(:chore) { create(:chore, created_by_user: user, name: "Brush", reward_pebbles: 1) }

    it "POST creates a streak bonus with normalized integer levels and returns html" do
      post "/chores/streak_bonuses",
        params:  {
          chore_streak_bonus: {
            name:     "Streak Master",
            chore_id: chore.id,
            kind:     "chore_streak",
            config:   {
              levels: [
                { threshold: "3", multiplier: "2", bonus_pebbles: "1" },
                # Fractional input is floored to integer per the
                # "multipliers are always integers" rule.
                { threshold: "7", multiplier: "1.9", bonus_pebbles: "0" },
                { threshold: "", multiplier: "", bonus_pebbles: "" }, # empty row dropped
              ],
            },
          },
        }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body["html"]).to include("Streak Master")
      bonus = ChoreStreakBonus.find(body["id"])
      expect(bonus.config["levels"]).to eq([
        { "threshold" => 3, "multiplier" => 2, "bonus_pebbles" => 1 },
        { "threshold" => 7, "multiplier" => 1, "bonus_pebbles" => 0 },
      ])
    end

    it "POST drops chore_id when kind is a pebble-threshold (chore-agnostic)" do
      post "/chores/streak_bonuses",
        params:  {
          chore_streak_bonus: {
            name:     "Daily 50",
            chore_id: chore.id, # client may post it; controller should ignore
            kind:     "daily_pebbles",
            config:   { levels: [{ threshold: "50", multiplier: "2", bonus_pebbles: "0" }] },
          },
        }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
      expect(response).to have_http_status(:created)
      bonus = ChoreStreakBonus.find(response.parsed_body["id"])
      expect(bonus.chore_id).to be_nil
    end

    it "DELETE removes the streak bonus" do
      b = create(:chore_streak_bonus, user: user, chore: chore, kind: :chore_streak)
      delete "/chores/streak_bonuses/#{b.id}"
      expect(response).to have_http_status(:no_content)
      expect(ChoreStreakBonus.where(id: b.id)).to be_empty
    end
  end

  describe "goals CRUD (merged with former achievements)" do
    let(:chore) { create(:chore, created_by_user: user, name: "Water", reward_pebbles: 1) }

    it "POST creates a pebbles goal that defaults to relative-earned" do
      post "/chores/goals",
        params:  {
          chore_goal: { name: "Lego Set", kind: "pebbles", target_value: 500 },
        }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
      expect(response).to have_http_status(:created)
      goal = ChoreGoal.find(response.parsed_body["id"])
      expect(goal.scope_mode).to eq("relative")
      expect(goal.tracking_mode).to eq("earned")
      expect(goal.target_value).to eq(500)
    end

    # A stale chore_id from a prior kind selection is nulled when the kind
    # doesn't use it.
    it "POST keeps chore_id for a chore-streak goal and nulls it for a kind that doesn't use it" do
      [["chore_streak", chore.id], ["total_completions", nil]].each do |kind, chore_id|
        post "/chores/goals",
          params:  { chore_goal: { name: kind, kind: kind, target_value: 7, chore_id: chore.id } }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        expect(response).to have_http_status(:created)
        goal = ChoreGoal.find(response.parsed_body["id"])
        expect(goal.kind).to eq(kind)
        expect(goal.chore_id).to eq(chore_id)
      end
    end

    it "POST relative chore_completions goal starts at 0/target even with prior completions" do
      create(:chore_completion, user: user, chore: chore)
      create(:chore_completion, user: user, chore: chore)
      post "/chores/goals",
        params:  {
          chore_goal: {
            name:         "100 waters",
            kind:         "chore_completions",
            scope_mode:   "relative",
            target_value: 100,
            chore_id:     chore.id,
          },
        }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
      expect(response).to have_http_status(:created)
      goal = ChoreGoal.find(response.parsed_body["id"])
      expect(goal.baseline_value).to eq(2)
      expect(goal.current_value).to eq(0)
    end

    it "DELETE archives the goal" do
      goal = create(:chore_goal, user: user, target_value: 50)
      delete "/chores/goals/#{goal.id}"
      expect(response).to have_http_status(:no_content)
      expect(goal.reload.archived_at).to be_present
    end

    describe "POST /chores/goals/:id/reopen" do
      it "clears achieved_at and stays open when conditions are no longer met" do
        goal = ChoreGoal.create!(
          user: user, name: "Saver", kind: :pebbles,
          scope_mode: :cumulative, tracking_mode: :saved, target_value: 10,
        )
        create(:chore_completion, user: user, chore: chore, paid_pebbles: 12)
        goal.refresh!
        expect(goal.reload.achieved_at).to be_present

        # User burns the balance back below target — goal would normally
        # stay locked. Reopen should let it drop back to outstanding.
        create(:chore_withdrawal, user: user, amount_pebbles: 50)

        post "/chores/goals/#{goal.id}/reopen"
        expect(response).to have_http_status(:ok)
        expect(goal.reload.achieved_at).to be_nil
        expect(response.parsed_body["achieved_at"]).to be_nil
      end

      it "re-locks immediately when the goal is still genuinely satisfied" do
        goal = ChoreGoal.create!(
          user: user, name: "Earner", kind: :pebbles,
          scope_mode: :cumulative, tracking_mode: :earned, target_value: 10,
        )
        create(:chore_completion, user: user, chore: chore, paid_pebbles: 25)
        goal.refresh!
        original = goal.reload.achieved_at
        expect(original).to be_present

        post "/chores/goals/#{goal.id}/reopen"
        expect(response).to have_http_status(:ok)
        reloaded = goal.reload.achieved_at
        expect(reloaded).to be_present
        expect(reloaded).to be > original
      end

      it "is a no-op (still allowed) on an already-outstanding goal" do
        goal = ChoreGoal.create!(
          user: user, name: "Future", kind: :pebbles,
          scope_mode: :cumulative, tracking_mode: :earned, target_value: 1000,
        )

        post "/chores/goals/#{goal.id}/reopen"
        expect(response).to have_http_status(:ok)
        expect(goal.reload.achieved_at).to be_nil
      end

      it "removes the awarded_pebbles bonus from balance when it drops back to outstanding" do
        goal = ChoreGoal.create!(
          user: user, name: "Bonus", kind: :pebbles,
          scope_mode: :cumulative, tracking_mode: :saved, target_value: 10,
          awarded_pebbles: 50,
        )
        create(:chore_completion, user: user, chore: chore, paid_pebbles: 12)
        goal.refresh!
        with_bonus = user.chore_balance
        create(:chore_withdrawal, user: user, amount_pebbles: 100)

        post "/chores/goals/#{goal.id}/reopen"
        expect(response).to have_http_status(:ok)
        expect(goal.reload.achieved_at).to be_nil
        # awarded_pebbles only counts via chore_goals.achieved — so dropping
        # the goal back to outstanding must remove its bonus from balance.
        expect(user.chore_balance).to eq(with_bonus - 100 - 50)
      end
    end
  end

  it "POST /chores/items creates a chore with target_count, notes_template and a day-reset cooldown" do
    template = 'Fed Whisper {Food Type:Select [Beef, Chicken, "Turkey, Shredded"]} with {Kibble Ounces:Numeric}oz kibble'
    expect {
      post "/chores/items",
        params:  {
          chore: {
            name: "Feed Whisper", reward_pebbles: 1, icon: "🧹", target_count: 5,
            notes_template: template, threshold_seconds: -1,
          },
        }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    }.to change(Chore, :count).by(1)
    expect(response).to have_http_status(:created)
    body = response.parsed_body["chore"]
    expect(body["target_count"]).to eq(5)
    expect(body["notes_template"]).to eq(template)
    chore = Chore.order(:id).last
    expect(chore.target_count).to eq(5)
    expect(chore.notes_template).to eq(template)
    expect(chore.cooldown_until_day_reset?).to be(true)
  end

  it "PATCH /chores/items puts a chore on the agenda" do
    allow(ChoreAgendaSyncWorker).to receive(:perform_async)
    chore = create(:chore, created_by_user: user)
    patch "/chores/items/#{chore.id}",
      params:  { chore: { show_on_agenda: true } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response.parsed_body.dig("chore", "show_on_agenda")).to be(true)
    expect(ChoreAgendaSyncWorker).to have_received(:perform_async).with(chore.chore_household_id)
  end

  it "PATCH /chores/items updates target_count" do
    chore = create(:chore, created_by_user: user, target_count: 1)
    patch "/chores/items/#{chore.id}",
      params:  { chore: { target_count: 3 } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(chore.reload.target_count).to eq(3)
  end

  it "PATCH bumps a chore until it's next done, and saving it again keeps the bump's start", :aggregate_failures do
    chore = create(:chore, created_by_user: user, priority: :normal)
    json = { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }

    patch "/chores/items/#{chore.id}", params: { chore: { priority_bump: "high" } }.to_json, headers: json
    expect(response.parsed_body["chore"]).to include("priority" => "high", "base_priority" => "normal")
    stamped = chore.reload.priority_bumped_at

    travel(1.hour) {
      patch "/chores/items/#{chore.id}", params: { chore: { priority_bump: "high" } }.to_json, headers: json
    }
    expect(chore.reload.priority_bumped_at).to eq(stamped)

    patch "/chores/items/#{chore.id}",
      params:  { chore: { priority_bump: "", escalate_after_days: "", skip_if_done_within_days: "2" } }.to_json,
      headers: json
    expect(chore.reload).to have_attributes(
      priority_bump:            nil,
      escalate_after_days:      nil,
      skip_if_done_within_days: 2,
    )
  end

  it "PATCH round-trips a hicon:<id> ref and returns the resolved data URL" do
    tiny_png_url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
    household = ChoreHousehold.create!(name: "Home", owner_user: user)
    user.update!(chore_household_id: household.id)
    icon = HouseholdIcon.create!(
      chore_household: household, uploaded_by_user: user,
      name: "Whisper", image_data: tiny_png_url,
    )
    chore = create(:chore, created_by_user: user, chore_household: household, icon: "🧹")

    patch "/chores/items/#{chore.id}",
      params:  { chore: { icon: "hicon:#{icon.id}" } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }

    expect(response).to have_http_status(:ok)
    expect(chore.reload.icon).to eq("hicon:#{icon.id}")

    body = response.parsed_body["chore"]
    expect(body["icon_ref"]).to eq("hicon:#{icon.id}")
    expect(body["icon"]).to      eq(tiny_png_url)
    expect(body["icon_kind"]).to eq("image")
  end

  it "POST /chores/items/:id/completion creates a completion + updates balance" do
    chore = create(:chore, created_by_user: user, name: "Walk", reward_pebbles: 5)
    expect {
      post "/chores/items/#{chore.id}/completion",
        headers: { "Accept" => "application/json" }
    }.to change(ChoreCompletion, :count).by(1)
    body = response.parsed_body
    expect(body["balance"]).to eq(5)
    # Canonical chore JSON in response — ChoreStore upserts directly from this.
    expect(body["chore"]["done_count_today"]).to eq(1)
    expect(body["chore"]["last_completed_at"]).to be_present
  end

  it "POST /chores/items/:id/anonymous_completion records a no-credit completion, at a client time if given" do
    chore = create(:chore, created_by_user: user, name: "Cans", reward_pebbles: 5)
    expect {
      post "/chores/items/#{chore.id}/anonymous_completion",
        params:  { note: "neighbor brought them up" }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    }.to change(ChoreCompletion, :count).by(1)
    expect(response).to have_http_status(:created)
    body = response.parsed_body
    expect(body["balance"]).to eq(0)
    expect(body["anonymous"]).to be(true)
    # The card paints as done (ring shows) so the user can see the work
    # was logged — just in grey (last_actor_anonymous=true) so it's
    # clear nobody got credit.
    expect(body["chore"]["done_count_today"]).to eq(1)
    expect(body["chore"]["last_actor_anonymous"]).to be(true)
    expect(body["chore"]["last_actor_username"]).to be_nil

    completion = ChoreCompletion.last
    expect(completion.anonymous).to be(true)
    expect(completion.payout_skipped).to be(true)
    expect(completion.paid_pebbles).to eq(0)
    expect(completion.note).to eq("neighbor brought them up")
    # No streak row created — anonymous doesn't advance the streak.
    expect(ChoreStreak.find_by(user: user, chore: chore)).to be_nil

    past = 3.hours.ago.iso8601(3)
    post "/chores/items/#{chore.id}/anonymous_completion",
      params:  { client_completed_at: past, note: "earlier" }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(ChoreCompletion.last.completed_at).to be_within(1.second).of(Time.iso8601(past))
  end

  describe "notification preferences" do
    it "defaults every kind ON and persists per-kind toggles" do
      get "/chores/notification_preferences", headers: { "Accept" => "application/json" }
      prefs = response.parsed_body["prefs"]
      User::CHORE_NOTIFY_KINDS.each { |k| expect(prefs[k.to_s]).to be(true) }

      patch "/chores/notification_preferences",
        params:  { chore_notify_prefs: { transfer_received: false, own_goal_achieved: false } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      prefs = response.parsed_body["prefs"]
      expect(prefs["transfer_received"]).to be(false)
      expect(prefs["own_goal_achieved"]).to be(false)
      expect(prefs["chore_assigned"]).to be(true)
      expect(user.reload.wants_chore_notification?(:transfer_received)).to be(false)
    end
  end

  it "flags anonymous completions in both histories, hiding the recorder and keeping the note" do
    chore = create(:chore, created_by_user: user, name: "Cans", reward_pebbles: 5)
    create(:chore_completion, chore: chore, user: user, paid_pebbles: 0,
                              completed_at: 1.hour.ago, day_key: ChoreDay.current,
                              payout_skipped: true, anonymous: true,
                              note: "neighbor brought them up")
    get "/chores/items/#{chore.id}/history", headers: { "Accept" => "application/json" }
    entry = response.parsed_body["entries"].first
    expect(entry["anonymous"]).to be(true)
    # User shouldn't show up as the actor — they only recorded it.
    expect(entry["actor_username"]).to be_nil
    # Note survives end-to-end so the modal can render it.
    expect(entry["note"]).to eq("neighbor brought them up")

    get "/chores/history", headers: { "Accept" => "application/json" }
    entry = response.parsed_body["entries"].find { |e| e["kind"] == "completion" }
    expect(entry["anonymous"]).to be(true)
  end

  it "POST /chores/hot_picks/:chore_id/rotate swaps out one pick for a replacement" do
    # 1 reward-band-1 chore that's already a hot pick; multiple
    # candidates available so a replacement can be found.
    picked = create(:chore, created_by_user: user, name: "Mop", reward_pebbles: 2)
    create(:chore_hot_pick, chore: picked, multiplier: 2.0, day_key: ChoreDay.current(user))
    # candidates for the replacement (same low band)
    3.times { create(:chore, created_by_user: user, reward_pebbles: 2) }
    expect {
      post "/chores/hot_picks/#{picked.id}/rotate",
        headers: { "Accept" => "application/json" }
    }.not_to(change { ChoreHotPick.where(day_key: ChoreDay.current(user)).count })
    body = response.parsed_body
    expect(body["removed_chore_id"]).to eq(picked.id)
    expect(body["replacement_chore_id"]).not_to eq(picked.id)
    expect(ChoreHotPick.exists?(day_key: ChoreDay.current(user), chore_id: picked.id)).to be(false)
    expect(ChoreHotPick.exists?(day_key: ChoreDay.current(user), chore_id: body["replacement_chore_id"])).to be(true)
  end

  it "POST /chores/items/:id/completion stores note + note_values from the body" do
    chore = create(
      :chore, created_by_user: user, name: "Feed Whisper", reward_pebbles: 1,
      notes_template: "Fed Whisper {Food Type} with {Kibble Ounces}oz kibble"
    )
    post "/chores/items/#{chore.id}/completion",
      params:  {
        chore_completion: {
          note:        "Fed Whisper Beef with 6oz kibble",
          note_values: { "Food Type" => "Beef", "Kibble Ounces" => 6 },
        },
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:created)
    completion = ChoreCompletion.last
    expect(completion.note).to eq("Fed Whisper Beef with 6oz kibble")
    expect(completion.metadata["note_values"]).to eq({
      "Food Type"     => "Beef",
      "Kibble Ounces" => 6,
    })
  end

  it "DELETE completion removes the most recent and updates balance" do
    chore = create(:chore, created_by_user: user, name: "Walk", reward_pebbles: 5)
    ChoreCompleter.new(chore, user).call
    expect(user.chore_balance).to eq(5)

    delete "/chores/items/#{chore.id}/completion", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(user.reload.chore_balance).to eq(0)
  end

  it "GET /chores/history.json returns entries + pagination shape" do
    chore = create(:chore, created_by_user: user, name: "Vacuum", reward_pebbles: 5)
    create(:chore_completion, chore: chore, user: user, paid_pebbles: 5)
    get "/chores/history.json", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["entries"].size).to eq(1)
    entry = body["entries"].first
    expect(entry["kind"]).to eq("completion")
    expect(entry["chore"]["name"]).to eq("Vacuum")
    expect(entry["chore"]["icon_kind"]).to be_present
    expect(entry["when_label"]).to be_present
    expect(body["total_count"]).to eq(1)
    expect(body["total_pages"]).to eq(1)
    expect(body["from"]).to eq(1)
    expect(body["to"]).to eq(1)
  end

  it "PATCH /chores/completions/:id edits the amount, timestamp and note; balance and day_key follow" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 5)
    completion = create(:chore_completion, chore: chore, user: user, paid_pebbles: 5)
    new_time = Time.zone.local(2026, 4, 15, 14, 30, 0)
    patch "/chores/completions/#{completion.id}",
      params:  { chore_completion: { paid_pebbles: 8, completed_at: new_time.iso8601, note: "moved" } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["balance"]).to eq(8)
    completion.reload
    expect(completion.paid_pebbles).to eq(8)
    expect(completion.completed_at.to_i).to eq(new_time.to_i)
    expect(completion.note).to eq("moved")
    expect(completion.day_key).to eq(ChoreDay.current(user, at: new_time))
  end

  # Multipliers are stored as historical record — not auto-applied to
  # paid_pebbles (which stays at its prior 5) — and other metadata survives.
  it "PATCH /chores/completions/:id stores multipliers and the hot_pick flag verbatim, keeping metadata" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 5)
    completion = create(
      :chore_completion, chore: chore, user: user,
      paid_pebbles: 5, hot_multiplier: 1.0, streak_multiplier: 1.0, metadata: { "imported_from" => "csv" }
    )
    patch "/chores/completions/#{completion.id}",
      params:  { chore_completion: { hot_multiplier: 2.0, streak_multiplier: 2.5, hot_pick: true } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    completion.reload
    expect(completion.hot_multiplier).to eq(2.0)
    expect(completion.streak_multiplier).to eq(2.5)
    expect(completion.metadata).to include("hot_pick" => true, "imported_from" => "csv")
    expect(completion.paid_pebbles).to eq(5)
  end

  it "GET /chores/history.json filters with `amount>N` across all three feeds" do
    chore_small = create(:chore, created_by_user: user, reward_pebbles: 1)
    chore_big   = create(:chore, created_by_user: user, reward_pebbles: 10)
    create(:chore_completion, chore: chore_small, user: user, paid_pebbles: 1, base_pebbles: 1)
    create(:chore_completion, chore: chore_big,   user: user, paid_pebbles: 10, base_pebbles: 10)
    create(:chore_withdrawal, user: user, amount_pebbles: 2, note: "small w")
    create(:chore_withdrawal, user: user, amount_pebbles: 9, note: "big w")

    get "/chores/history.json", params: { q: "amount>5" }, headers: { "Accept" => "application/json" }
    body = response.parsed_body
    amounts = body["entries"].map { |e| e["amount_pebbles"] || e["paid_pebbles"] }.compact.uniq.sort
    expect(amounts).to eq([9, 10])
  end

  it "GET /chores/history.json filters with .query (note + chore name + time)" do
    cat = create(:chore, created_by_user: user, name: "Brush kitty")
    dog = create(:chore, created_by_user: user, name: "Feed dog")
    create(
      :chore_completion, chore: cat, user: user, note: "morning",
      completed_at: 2.days.ago, day_key: 2.days.ago.to_date
    )
    create(
      :chore_completion, chore: dog, user: user, note: "evening",
      completed_at: 1.day.ago, day_key: 1.day.ago.to_date
    )

    get "/chores/history.json", params: { q: "kitty" }, headers: { "Accept" => "application/json" }
    names = response.parsed_body["entries"].map { |e| e.dig("chore", "name") }
    expect(names).to include("Brush kitty")
    expect(names).not_to include("Feed dog")

    get "/chores/history.json", params: { q: "notes:evening" }, headers: { "Accept" => "application/json" }
    names = response.parsed_body["entries"].map { |e| e.dig("chore", "name") }
    expect(names).to include("Feed dog")
    expect(names).not_to include("Brush kitty")
  end

  it "GET /chores/history.json reports per-page counts, page, window, total" do
    chore = create(:chore, created_by_user: user, name: "Walk")
    60.times { |i|
      create(
        :chore_completion, chore: chore, user: user,
        completed_at: i.hours.ago, day_key: ChoreDay.current(user)
      )
    }
    get "/chores/history.json", headers: { "Accept" => "application/json" }
    body = response.parsed_body
    expect(body["page"]).to eq(1)
    expect(body["total_pages"]).to eq(2)
    expect(body["page_completions"]).to eq(50)
    expect(body["page_withdrawals"]).to eq(0)
    expect(body["from"]).to eq(1)
    expect(body["to"]).to eq(50)
    expect(body["total_count"]).to eq(60)
  end

  it "GET /chores/history.json mixes completions + withdrawals newest first" do
    chore = create(:chore, created_by_user: user, name: "Mix")
    create(
      :chore_completion, chore: chore, user: user, paid_pebbles: 3,
      completed_at: 2.hours.ago
    )
    create(:chore_withdrawal, user: user, amount_pebbles: 2, note: "candy")
    get "/chores/history.json", headers: { "Accept" => "application/json" }
    kinds = response.parsed_body["entries"].pluck("kind")
    expect(kinds).to eq(["withdrawal", "completion"])
  end

  it "GET /chores/recent_history returns the latest 10 mixed entries" do
    chore = create(:chore, created_by_user: user, name: "Walk")
    12.times { |i|
      create(
        :chore_completion, chore: chore, user: user, paid_pebbles: 1,
        completed_at: (i + 1).hours.ago, day_key: ChoreDay.current(user)
      )
    }
    create(:chore_withdrawal, user: user, amount_pebbles: 3, note: "snack")
    get "/chores/recent_history", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["entries"].size).to eq(10)
    # Newest = the just-created withdrawal.
    expect(body["entries"].first["kind"]).to eq("withdrawal")
    expect(body["entries"].first["note"]).to eq("snack")
    expect(body["balance"]).to be_a(Integer)
  end

  # ----------------------------------------------------------------
  # Header pill contract: `today_earnings` is THE canonical number
  # behind the balance pill on every chores page. Every endpoint that
  # could conceivably drive a balance UI update MUST return it, even
  # when the action itself doesn't move it (withdrawals don't touch
  # today_earnings, but the client still funnels through the same
  # writer). These specs lock the contract so the next refactor
  # can't silently regress the pill back to lifetime balance.
  # ----------------------------------------------------------------

  describe "today_earnings is always returned" do
    let(:chore) { create(:chore, created_by_user: user, reward_pebbles: 7) }

    before do
      # Two paid completions today + one paid yesterday — today_earnings
      # should be 14 regardless of lifetime balance.
      create(:chore_completion, chore: chore, user: user, paid_pebbles: 7, day_key: ChoreDay.current(user))
      create(:chore_completion, chore: chore, user: user, paid_pebbles: 7, day_key: ChoreDay.current(user))
      create(:chore_completion, chore: chore, user: user, paid_pebbles: 7, day_key: ChoreDay.current(user) - 1)
    end

    it "is returned by completion, edit and history endpoints, distinct from the balance" do
      post "/chores/items/#{chore.id}/completion", headers: { "Accept" => "application/json" }
      body = response.parsed_body
      expect(body["today_earnings"]).to eq(user.reload.chore_completions.where(day_key: ChoreDay.current(user)).sum(:paid_pebbles))
      expect(body["today_earnings"]).not_to eq(body["balance"])

      patch "/chores/completions/#{user.chore_completions.first.id}",
        params:  { chore_completion: { note: "edit" } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response.parsed_body).to have_key("today_earnings")

      ["/chores/history.json", "/chores/recent_history"].each do |path|
        get path, headers: { "Accept" => "application/json" }
        expect(response.parsed_body).to have_key("today_earnings"), path
      end
    end

    it "drops by a deleted completion's pay, and stays put while withdrawals move the lifetime balance" do
      today = -> { user.chore_completions.where(day_key: ChoreDay.current(user)).sum(:paid_pebbles) }
      completion = user.chore_completions.where(day_key: ChoreDay.current(user)).first
      pre = today.call
      delete "/chores/completions/#{completion.id}", headers: { "Accept" => "application/json" }
      expect(response.parsed_body["today_earnings"]).to eq(pre - completion.paid_pebbles)

      pre_today = today.call
      at = 3.hours.ago.change(usec: 0)
      post "/chores/withdrawals",
        params:  { chore_withdrawal: { amount_pebbles: 1, note: "snack", created_at: at.iso8601 } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["today_earnings"]).to eq(pre_today)
      withdrawal = user.chore_withdrawals.order(:created_at).last
      expect(withdrawal.created_at.to_i).to eq(at.to_i)

      delete "/chores/withdrawals/#{withdrawal.id}", headers: { "Accept" => "application/json" }
      expect(response.parsed_body["today_earnings"]).to eq(pre_today)
    end
  end

  it "GET /chores/sync lookahead emits all 7 days, even when no chores are scheduled" do
    # No scheduled chores → every day in the 7-day window is still
    # present as an empty array. Otherwise the client renders the
    # next non-empty day at the top and the user reads it as
    # "tomorrow."
    create(:chore, created_by_user: user, one_off: true, name: "today only")
    get "/chores/sync", headers: { "Accept" => "application/json" }
    body = response.parsed_body
    today = ChoreDay.current(user)
    expected_keys = ((today + 1)..(today + 7)).map(&:iso8601)
    expect(body["lookahead"].keys.sort).to eq(expected_keys.sort)
    expect(body["lookahead"].values).to all(eq([]))
  end

  it "GET /chores/sync lookahead surfaces sub-chores with future marked_due_at on their marked day" do
    parent = create(:chore, created_by_user: user, name: "Projects", one_off: false)
    tomorrow = ChoreDay.current(user) + 1
    sub = create(
      :chore,
      created_by_user: user,
      parent_chore:    parent,
      one_off:         true,
      name:            "Install fan",
      marked_due_at:   ChoreDay.starts_at(tomorrow, user),
    )
    get "/chores/sync", headers: { "Accept" => "application/json" }
    body = response.parsed_body
    expect(body["lookahead"][tomorrow.iso8601]).to include(sub.id)
  end

  it "PATCH /chores/items/:id returns a fresh lookahead so an edited due date appears in Upcoming immediately" do
    parent = create(:chore, created_by_user: user, name: "Projects", one_off: false)
    sub = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, name: "Install fan")
    new_day = ChoreDay.current(user) + 3
    patch "/chores/items/#{sub.id}",
      params:  { chore: { marked_due_at: new_day.iso8601 } }.to_json,
      headers: { "Content-Type" => "application/json", "Accept" => "application/json" }
    body = response.parsed_body
    expect(body["lookahead"]).to be_a(Hash)
    expect(body["lookahead"][new_day.iso8601]).to include(sub.id)
  end

  describe "pebble transfers" do
    let(:recipient) { create(:user) }

    before do
      share_chore_household!(user, recipient)
      chore = create(:chore, created_by_user: user, reward_pebbles: 40)
      create(
        :chore_completion, chore: chore, user: user, paid_pebbles: 40, base_pebbles: 40,
        payout_skipped: false, day_key: ChoreDay.current(user) - 1
      )
    end

    it "POST /chores/transfers creates a transfer and moves balance both sides" do
      post "/chores/transfers",
        params:  { chore_transfer: { to_user_id: recipient.id, amount_pebbles: 15, note: "lunch" } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body["amount_pebbles"]).to eq(15)
      expect(body["balance"]).to eq(25)
      expect(body).to have_key("today_earnings")
      expect(user.reload.chore_balance).to eq(25)
      expect(recipient.reload.chore_balance).to eq(15)
    end

    it "rejects a transfer exceeding sender balance, or to a non-household user" do
      stranger = create(:user)
      [[recipient.id, 999], [stranger.id, 5]].each do |to, amount|
        post "/chores/transfers",
          params:  { chore_transfer: { to_user_id: to, amount_pebbles: amount } }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect(ChoreTransfer.count).to eq(0)
    end

    it "surfaces transfers in both histories with direction + counterparty" do
      create(:chore_transfer, from_user: user, to_user: recipient, amount_pebbles: 7, note: "n")
      create(:chore_transfer, from_user: recipient, to_user: user, amount_pebbles: 3, note: nil)
      get "/chores/history.json", headers: { "Accept" => "application/json" }
      body = response.parsed_body
      transfers = body["entries"].select { |e| e["kind"] == "transfer" }
      expect(transfers.pluck("direction").sort).to eq(%w[incoming outgoing])
      outgoing = transfers.find { |t| t["direction"] == "outgoing" }
      expect(outgoing["counterparty_username"]).to eq(recipient.username)
      expect(outgoing["amount_pebbles"]).to eq(7)
      expect(body["transfer_count"]).to eq(2)
      expect(body["page_transfers"]).to eq(2)

      get "/chores/recent_history", headers: { "Accept" => "application/json" }
      expect(response.parsed_body["entries"].pluck("kind")).to include("transfer")
    end

    it "PATCH /chores/transfers/:id updates amount + note (sender only)" do
      transfer = create(:chore_transfer, from_user: user, to_user: recipient, amount_pebbles: 5, note: "old")
      patch "/chores/transfers/#{transfer.id}",
        params:  { chore_transfer: { amount_pebbles: 8, note: "new" } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      transfer.reload
      expect(transfer.amount_pebbles).to eq(8)
      expect(transfer.note).to eq("new")
    end

    it "DELETE /chores/transfers/:id refunds both balances (sender only)" do
      transfer = create(:chore_transfer, from_user: user, to_user: recipient, amount_pebbles: 12)
      pre_sender = user.chore_balance
      pre_recipient = recipient.chore_balance
      delete "/chores/transfers/#{transfer.id}", headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      expect(user.reload.chore_balance).to eq(pre_sender + 12)
      expect(recipient.reload.chore_balance).to eq(pre_recipient - 12)
    end

    it "PATCH/DELETE /chores/transfers/:id is forbidden for non-sender" do
      # Fund the recipient so they can BE a sender on a transfer back.
      ch = create(:chore, created_by_user: recipient, reward_pebbles: 10)
      create(
        :chore_completion, chore: ch, user: recipient, paid_pebbles: 10, base_pebbles: 10,
        payout_skipped: false, day_key: ChoreDay.current(recipient) - 1
      )
      transfer = create(:chore_transfer, from_user: recipient, to_user: user, amount_pebbles: 3)
      patch "/chores/transfers/#{transfer.id}",
        params:  { chore_transfer: { amount_pebbles: 99 } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:not_found)
      delete "/chores/transfers/#{transfer.id}", headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:not_found)
    end
  end

  it "PATCH /chores/withdrawals/:id updates amount + note" do
    withdrawal = create(:chore_withdrawal, user: user, amount_pebbles: 5, note: "x")
    patch "/chores/withdrawals/#{withdrawal.id}",
      params:  { chore_withdrawal: { amount_pebbles: 7, note: "y" } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    withdrawal.reload
    expect(withdrawal.amount_pebbles).to eq(7)
    expect(withdrawal.note).to eq("y")
  end

  it "POST completion accepts overrides from an edited pending push" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 5)
    when_at = Time.current.change(usec: 0) - 30.minutes
    post "/chores/items/#{chore.id}/completion",
      params:  {
        client_completed_at: when_at.iso8601,
        chore_completion:    {
          note:              "from queue",
          hot_multiplier:    2.0,
          streak_multiplier: 2.5,
          hot_pick:          true,
        },
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:created)
    completion = user.chore_completions.last
    # Multipliers are historical record — paid_pebbles still driven by
    # the completer (5 base × 1× combined).
    expect(completion.note).to eq("from queue")
    expect(completion.hot_multiplier).to eq(2.0)
    expect(completion.streak_multiplier).to eq(2.5)
    expect(completion.metadata["hot_pick"]).to be(true)
    expect(completion.paid_pebbles).to eq(5)
  end

  it "DELETE /chores/completions/:id removes and updates balance" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 5)
    completion = create(:chore_completion, chore: chore, user: user, paid_pebbles: 5)
    delete "/chores/completions/#{completion.id}", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(user.reload.chore_balance).to eq(0)
  end

  # The offline queue must never lose events, however old.
  it "POST completion honours client_completed_at when provided, however old" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 5)
    [30.minutes.ago, 90.days.ago].each do |when_at|
      when_at = when_at.change(usec: 0)
      post "/chores/items/#{chore.id}/completion",
        params:  { client_completed_at: when_at.iso8601 }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:created)
      expect(user.chore_completions.order(:id).last.completed_at.to_i).to eq(when_at.to_i)
    end
  end

  it "GET /chores/csrf returns a fresh token + balance" do
    create(:chore_completion, user: user, paid_pebbles: 7)
    get "/chores/csrf", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["token"]).to be_present
    expect(body["balance"]).to eq(7)
  end

  it "GET /chores/items/:id/state returns canonical chore JSON + server_ts" do
    chore = create(:chore, created_by_user: user, reward_pebbles: 4)
    create(:chore_completion, chore: chore, user: user, paid_pebbles: 4)
    get "/chores/items/#{chore.id}/state", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["chore"]["id"]).to eq(chore.id)
    expect(body["chore"]["done_count_today"]).to eq(1)
    expect(body["chore"]["last_completed_at"]).to be_present
    expect(body["chore"]["today_visible"]).to be(true).or be(false)
    expect(body["server_ts"]).to be_present
  end

  it "editing a completion today → yesterday recomputes cooldown, today_visible, streak, sync visibility" do
    chore = create(
      :chore, created_by_user: user, name: "Spray", reward_pebbles: 3,
      threshold_seconds: 6 * 3600,
      show_on_today_view: :when_available,
      recurrence: { freq: :never }
    )
    travel_to Time.zone.local(2026, 4, 15, 14, 0, 0) do
      result = ChoreCompleter.new(chore, user).call
      completion = result.completion
      # Before the edit: completed today → today_visible via frozen
      # layout, cooldown still ticking.
      pre = ChoreSerializer.new(chore, viewer: user).as_json
      expect(pre[:done_count_today]).to eq(1)
      expect(pre[:today_visible]).to be(true)

      since_ts = Time.current
      travel 30.minutes
      yesterday = 1.day.ago

      patch "/chores/completions/#{completion.id}",
        params:  { chore_completion: { completed_at: yesterday.iso8601 } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)

      # Response payload's canonical chore JSON reflects the edit.
      body = response.parsed_body
      expect(body["chore"]["done_count_today"]).to eq(0)
      # Cooldown elapsed (yesterday 2pm + 6h was long ago) — for
      # `when_available` the card stays today_visible: true.
      expect(body["chore"]["today_visible"]).to be(true)

      # Streak rebuilt: day_key moved to yesterday's chore-day.
      streak = ChoreStreak.find_by(user_id: user.id, chore_id: chore.id)
      expect(streak.last_completed_day).to eq(ChoreDay.current(user, at: yesterday))

      # Sync's incremental filter catches the backwards-moved edit
      # via updated_at, not just completed_at.
      get "/chores/sync?since=#{since_ts.iso8601}",
        headers: { "Accept" => "application/json" }
      sync = response.parsed_body
      expect(sync["chores"].pluck("id")).to include(chore.id)
    end
  end

  it "GET /chores/sync delta includes after_chore followers whose anchor was just completed" do
    # Sub-chore-style "Fold Laundry" follows "Laundry" via :after_chore.
    # When the anchor (Laundry) gets completed mid-day, the follower's
    # today_visible / due_today / scheduled_due_on all flip — but the
    # follower itself wasn't completed and its updated_at didn't bump.
    # Without explicitly pulling followers into the delta, the page
    # would only surface Fold Laundry after a reload.
    travel_to Time.zone.local(2026, 4, 15, 12, 0, 0) do
      anchor = create(
        :chore, created_by_user: user, name: "Laundry",
        show_on_today_view: :when_scheduled, recurrence: { freq: :never }
      )
      follower = create(
        :chore, created_by_user: user, name: "Fold Laundry",
        show_on_today_view: :when_scheduled,
        recurrence: { freq: :after_chore, anchor_chore_id: anchor.id, interval: 0, unit: :day }
      )
      since_ts = Time.current
      travel 1.minute
      ChoreCompleter.new(anchor, user).call

      get "/chores/sync?since=#{since_ts.iso8601}",
        headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      delta_ids = body["chores"].pluck("id")
      expect(delta_ids).to include(anchor.id, follower.id)
      follower_json = body["chores"].find { |c| c["id"] == follower.id }
      expect(follower_json["today_visible"]).to be(true)
      expect(follower_json["due_today"]).to be(true)
    end
  end

  it "GET /chores/sync delta includes household chores completed by another member" do
    # Household-shared chores affect every member's done_count_today /
    # last_actor / today_visible, but ChoreCompletion create doesn't
    # bump chore.updated_at — so the delta has to widen the touched_ids
    # filter to the whole household, not just current_user, or a
    # reconnecting tab silently misses partner completions.
    household = create(:chore_household, owner_user: user)
    partner = create(:user)
    create(:chore_household_membership, chore_household: household, user: partner, role: :member)
    user.reload
    partner.reload

    chore = create(
      :chore, created_by_user: user, name: "Puppy Down",
      chore_household: household, sharing_mode: :household,
      recurrence: { freq: :never }
    )

    travel_to Time.zone.local(2026, 4, 15, 12, 0, 0) do
      since_ts = Time.current
      travel 1.minute
      ChoreCompleter.new(chore, partner).call

      get "/chores/sync?since=#{since_ts.iso8601}",
        headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["chores"].pluck("id")).to include(chore.id)
      delta = body["chores"].find { |c| c["id"] == chore.id }
      expect(delta["done_count_today"]).to eq(1)
      expect(delta["last_actor_username"]).to eq(partner.username)
    end
  end

  it "GET /chores/sync ignores a `since` from a prior chore-day and returns the full set" do
    # Cross-day rollover: hot picks rotate, today_visible flips,
    # done_count_today resets. A naïve `since`-filtered diff would
    # leave yesterday's hot-strip lingering on the client.
    untouched_yesterday = create(:chore, created_by_user: user, name: "Untouched")

    travel_to Time.zone.local(2026, 4, 15, 12, 0, 0) do
      get "/chores/sync?since=#{(1.day.ago).iso8601}",
        headers: { "Accept" => "application/json" }
      body = response.parsed_body
      ids = body["chores"].pluck("id")
      # Without the cross-day fix, the untouched chore would be
      # filtered out (no updated_at change, no completions in window).
      expect(ids).to include(untouched_yesterday.id)
    end
  end

  it "GET /chores/sync returns canonical chore JSON for changed chores" do
    keeper = create(:chore, created_by_user: user, name: "Vacuum")
    archived = create(:chore, created_by_user: user, name: "Old", archived_at: 1.hour.ago)
    create(:chore_completion, chore: keeper, user: user, paid_pebbles: 3)

    get "/chores/sync", headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["server_ts"]).to be_present
    expect(body["balance"]).to be_a(Integer)
    ids = body["chores"].pluck("id")
    expect(ids).to include(keeper.id)
    # `active_chore_ids` is the canonical accessible-id list — the
    # client prunes anything in its cache that isn't in it. Replaces
    # the older `archived_chore_ids` removal-list contract: instead of
    # enumerating what to drop, we enumerate what exists, and absence
    # is the removal signal.
    expect(body["active_chore_ids"]).to include(keeper.id)
    expect(body["active_chore_ids"]).not_to include(archived.id)
    keeper_payload = body["chores"].find { |c| c["id"] == keeper.id }
    expect(keeper_payload["name"]).to eq("Vacuum")
    expect(keeper_payload["icon_kind"]).to be_present
  end

  it "day-reset cooldown blocks a second payout the same chore-day, allows after day flip" do
    # Pin time mid-morning so +5h doesn't cross the 4am cutoff and
    # split the test's "same chore-day" assumption.
    travel_to Time.zone.local(2026, 4, 15, 10, 0, 0) do
      chore = create(:chore, created_by_user: user, reward_pebbles: 5, threshold_seconds: -1)
      first = ChoreCompleter.new(chore, user, at: Time.current).call
      expect(first.completion.payout_skipped).to be(false)
      second = ChoreCompleter.new(chore, user, at: 5.hours.from_now).call
      expect(second.completion.payout_skipped).to be(true)
      # Different chore-day → cooldown elapsed.
      expect(chore.cooldown_elapsed?(
               user, last_completion: second.completion,
        now: 26.hours.from_now
      )).to be(true)
    end
  end

  # The unified page is now a DATA-FREE shell — no inline chores JSON,
  # no @chores_json ivars. The client hydrates everything from
  # localStorage + /chores/sync. Ordering / visibility / today_visible
  # are asserted against the same /chores/sync payload the client
  # consumes at runtime.
  def sync_json
    get "/chores/sync", headers: { "Accept" => "application/json" }
    raise "/chores/sync did not return JSON" unless response.media_type == "application/json"

    JSON.parse(response.body)
  end

  it "PATCH /chores/order saves per-user ordering that /chores/sync honors, new chores at the end" do
    a = create(:chore, created_by_user: user, name: "Alpha")
    b = create(:chore, created_by_user: user, name: "Bravo")
    c = create(:chore, created_by_user: user, name: "Charlie")

    patch "/chores/order",
      params:  { ids: [c.id, a.id, b.id] }.to_json,
      headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    create(:chore, created_by_user: user, name: "Zulu")

    names = sync_json["chores"].pluck("name")
    expect(names.index("Charlie")).to be < names.index("Alpha")
    expect(names.index("Alpha")).to be < names.index("Bravo")
    expect(names.index("Bravo")).to be < names.index("Zulu")
  end

  it "Today view keeps an item visible after completion even when the enum would hide it" do
    # `:when_available` would hide after a payout (cooldown not elapsed),
    # but the frozen-layout rule wins: any chore with completions today
    # stays on the list. Verified through the /chores/sync payload's
    # `today_visible` flag — the same field the client ChoreStore reads.
    chore = create(
      :chore, created_by_user: user,
      reward_pebbles: 3, threshold_seconds: 6 * 3600,
      show_on_today_view: :when_available,
      recurrence: { freq: :never }
    )
    ChoreCompleter.new(chore, user).call
    payload = sync_json["chores"].find { |c| c["id"] == chore.id }
    expect(payload).to be_present
    expect(payload["today_visible"]).to be(true)
  end

  describe "GET /chores/archived" do
    let(:parent) {
      create(:chore, created_by_user: user, name: "Exercise", one_off: false, reward_pebbles: 0)
    }

    # Active chores still show as options in the parent-chore dropdown, so the
    # listing is read from the unarchive forms. A hicon ref is resolved to the
    # data URL an <img> feeds on, never leaked into the page as text.
    it "lists archived chores, not active ones, with their icons resolved", :aggregate_failures do
      household = ChoreHousehold.create!(name: "H", owner_user: user).tap { |h|
        user.update!(chore_household_id: h.id)
      }
      tiny_png = "data:image/png;base64," \
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
      icon = HouseholdIcon.create!(
        chore_household:  household,
        uploaded_by_user: user,
        name:             "Cat",
        keywords:         "",
        image_data:       tiny_png,
      )
      archived_sub = create(
        :chore,
        created_by_user: user,
        name:            "Plunge",
        parent_chore:    parent,
        one_off:         true,
        reward_pebbles:  3,
      )
      archived_sub.update!(archived_at: Time.current)
      feed = create(
        :chore, created_by_user: user, name: "Feed Cat", icon: "hicon:#{icon.id}", reward_pebbles: 1
      )
      feed.update!(archived_at: Time.current)
      active = create(:chore, created_by_user: user, name: "Wash Dishes", one_off: false)

      get chores_archived_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Plunge", chore_routes_unarchive_path(archived_sub))
      expect(response.body).not_to include(chore_routes_unarchive_path(active))
      expect(response.body).not_to include("hicon:#{icon.id}")
      expect(response.body).to include(tiny_png)
    end

    it "filters via the same search syntax as history (bare word + archived_at operator)" do
      old = create(:chore, created_by_user: user, name: "Bathroom Light")
      old.update!(archived_at: Time.zone.parse("2026-06-15 00:00:00"))
      new_one = create(:chore, created_by_user: user, name: "Bathroom Fan")
      new_one.update!(archived_at: Time.zone.parse("2026-07-25 00:00:00"))

      get chores_archived_path, params: { q: "light archived_at<2026-07-22" }

      expect(response.body).to include(chore_routes_unarchive_path(old))
      expect(response.body).not_to include(chore_routes_unarchive_path(new_one))
    end

    it "paginates with 25 per page" do
      Time.use_zone("America/Denver") {
        30.times { |i|
          create(:chore, created_by_user: user, name: "Old ##{i}").update!(archived_at: (i + 1).days.ago)
        }
      }

      get chores_archived_path
      expect(response.body.scan("/unarchive").size).to eq(25)

      get chores_archived_path, params: { page: 2 }
      expect(response.body.scan("/unarchive").size).to eq(5)
    end

    it "unarchives with a broadcast, and edits an archived sub-chore without unarchiving it" do
      sub = create(
        :chore,
        created_by_user: user,
        name:            "Plunge",
        parent_chore:    parent,
        one_off:         true,
        reward_pebbles:  3,
      )
      sub.update!(archived_at: Time.current)

      patch chore_routes_item_path(sub),
        params:  {
          chore: { name: "Plunge", one_off: "0", parent_chore_id: parent.id.to_s, reward_pebbles: "4" },
        },
        headers: { "Referer" => chores_archived_path }

      expect(response).to redirect_to(chores_archived_path)
      expect(sub.reload).to have_attributes(one_off: false, parent_chore_id: parent.id, reward_pebbles: 4)
      expect(sub.archived_at).to be_present

      expect(ChoreBroadcaster).to receive(:broadcast_changes!).with(user, kind_of(Chore)).at_least(:once)

      post chore_routes_unarchive_path(sub)

      expect(response).to redirect_to(chores_archived_path)
      expect(sub.reload.archived_at).to be_nil
    end
  end

  # The bulk group-mapping page: one row per chore with its groups editable in
  # place. The page itself only lists and gates; the save it fires is the ordinary
  # PATCH /chores/items/:id (tags_csv).
  describe "GET /chores/groups" do
    it "lists every active chore with its groups as toggle chips", :aggregate_failures do
      create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home", "Shared"], icon: "🧹")
      create(:chore, created_by_user: user, name: "Feed cat", tags: ["Pets"])

      get chores_groups_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Vacuum", "Feed cat", "🧹")
      # The palette is the union of everything set, drawn on every row.
      ["Home", "Pets", "Shared"].each do |group|
        expect(response.body).to include("data-group=\"#{group}\"")
      end
      # A chore's own groups come up pressed.
      expect(response.body).to include("aria-pressed=\"true\">Home", "aria-pressed=\"true\">Pets")
    end

    it "renders with no chores" do
      user.update!(chore_household_id: ChoreHousehold.create!(name: "H", owner_user: user).id)

      get chores_groups_path

      expect(response).to have_http_status(:ok)
    end

    it "turns a non-manager household member away" do
      household = ChoreHousehold.create!(name: "H", owner_user: create(:user))
      household.memberships.create!(user_id: user.id, role: :member)
      user.update!(chore_household_id: household.id)

      get chores_groups_path

      expect(response).to have_http_status(:redirect)
    end
  end
end
