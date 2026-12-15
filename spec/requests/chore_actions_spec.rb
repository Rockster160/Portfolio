require "rails_helper"

# What can be done to a chore besides completing it: mark it due, wave it off
# for a while, pin it to the Dailies, or do any of these to several at once.
RSpec.describe "Chore actions", type: :request do
  let(:user) { create(:user) }

  before { sign_in(user) }

  def json = response.parsed_body

  describe "marking due" do
    let!(:chore) { create(:chore, created_by_user: user, name: "Vacuum") }

    describe "POST /chores/items/:id/mark_due" do
      it "stamps marked_due_at and returns the serialized chore" do
        post "/chores/items/#{chore.id}/mark_due"
        expect(response).to have_http_status(:ok)
        expect(chore.reload.marked_due_at).to be_present
        expect(Time.iso8601(json.dig("chore", "marked_due_at"))).to be_within(1.second).of(chore.marked_due_at)
        expect(json.dig("chore", "today_visible")).to be(true)
        expect(json.dig("chore", "due_today")).to be(true)
      end

      it "refreshes the timestamp on re-mark" do
        chore.update!(marked_due_at: 2.days.ago)
        old = chore.marked_due_at
        post "/chores/items/#{chore.id}/mark_due"
        expect(chore.reload.marked_due_at).to be > old
      end

      it "rejects chores the viewer cannot access" do
        stranger = create(:chore, name: "Not yours")
        post "/chores/items/#{stranger.id}/mark_due"
        expect(response).to have_http_status(:not_found).or have_http_status(:redirect)
        expect(stranger.reload.marked_due_at).to be_nil
      end
    end

    describe "DELETE /chores/items/:id/mark_due" do
      it "clears marked_due_at, and is a no-op when not currently marked" do
        [Time.current, nil].each do |stamp|
          chore.update!(marked_due_at: stamp)
          delete "/chores/items/#{chore.id}/mark_due"
          expect(response).to have_http_status(:ok)
          expect(chore.reload.marked_due_at).to be_nil
        end
      end
    end

    describe "PATCH /chores/items/:id with marked_due_at date string (form path)" do
      it "converts the date string to the chore-day start in the viewer's zone" do
        target = ChoreDay.current(user) + 3
        patch "/chores/items/#{chore.id}",
          params:  { chore: { marked_due_at: target.iso8601 } }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        expect(response).to have_http_status(:ok)
        expect(chore.reload.marked_due_at).to eq(ChoreDay.starts_at(target, user))
      end

      it "clears the stamp on a blank or unparseable submission" do
        ["", "not a date"].each do |value|
          chore.update!(marked_due_at: Time.current)
          patch "/chores/items/#{chore.id}",
            params:  { chore: { marked_due_at: value } }.to_json,
            headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
          expect(response).to have_http_status(:ok)
          expect(chore.reload.marked_due_at).to be_nil
        end
      end
    end
  end

  # Waving a chore off WITHOUT settling the occurrence — the "not today" the
  # chore model had no way to say. The other gesture, `occurrence_skipped`
  # (chore_completions#skip), lets the occurrence go and sends the chore away
  # until it is next due; this one leaves the cycle exactly where it was.
  #
  # The thing most worth pinning down is what a dismissal does NOT do: no
  # completion row, so nobody is credited, nothing is paid, and no streak is
  # touched. "Not relevant today" must not cost anything.
  describe "dismissing" do
    let!(:chore) { create(:chore, created_by_user: user, name: "Vacuum", reward_pebbles: 5) }

    describe "POST /chores/items/:chore_id/dismiss" do
      it "waves it off for the chore-day and says so in the serialized chore" do
        post "/chores/items/#{chore.id}/dismiss", params: { span: "day" }

        expect(response).to have_http_status(:ok)
        expect(chore.reload.dismissed_until).to eq(ChoreDay.current(user))
        expect(json.dig("chore", "dismissed")).to be(true)
        expect(json.dig("chore", "dismissed_until")).to eq(ChoreDay.current(user).iso8601)
      end

      # Calendar arithmetic for a month, not 30 days: "not this month" said on
      # the 31st should not quietly become five weeks.
      it "defaults to the day, and reaches a week or a calendar month out" do
        today = ChoreDay.current(user)
        [[{}, today], [{ span: "week" }, today + 7], [{ span: "month" }, today + 1.month]].each do |params, until_day|
          post "/chores/items/#{chore.id}/dismiss", params: params

          expect(chore.reload.dismissed_until).to eq(until_day), params.to_s
        end
      end

      # The whole point of the gesture. A dismissal that cost a payout or broke a
      # streak would be a skip wearing a softer word.
      it "writes no completion, pays nothing and credits nobody" do
        expect { post "/chores/items/#{chore.id}/dismiss", params: { span: "day" } }
          .not_to change(ChoreCompletion, :count)

        expect(user.reload.chore_balance).to eq(0)
        expect(json.dig("chore", "progress_count")).to eq(0)
        expect(json.dig("chore", "skipped_today")).to be(false)
      end

      # `today_visible?` answers "would this have been on Today", and carryover
      # and the lookahead are built on that answer. A dismissal greys the chore;
      # it does not take it off the day.
      it "leaves the chore on Today, greyed rather than gone" do
        # Marked due, so it is genuinely ON the day before being waved off -
        # otherwise `today_visible` would be answering about the schedule rather
        # than about the dismissal.
        chore.update!(marked_due_at: Time.current)

        post "/chores/items/#{chore.id}/dismiss", params: { span: "day" }

        expect(json.dig("chore", "today_visible")).to be(true)
        expect(json.dig("chore", "dismissed")).to be(true)
      end

      it "refuses a span it doesn't know rather than guessing one" do
        post "/chores/items/#{chore.id}/dismiss", params: { span: "fortnight" }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(chore.reload.dismissed_until).to be_nil
      end

      it "rejects a chore the viewer cannot reach" do
        stranger = create(:chore, name: "Not yours")
        post "/chores/items/#{stranger.id}/dismiss", params: { span: "day" }

        expect(response).to have_http_status(:not_found).or have_http_status(:redirect)
        expect(stranger.reload.dismissed_until).to be_nil
      end
    end

    describe "DELETE /chores/items/:chore_id/dismiss" do
      it "brings it back now instead of when the wave-off runs out, and is fine repeated" do
        chore.update!(dismissed_until: ChoreDay.current(user) + 7)

        delete "/chores/items/#{chore.id}/dismiss"

        expect(response).to have_http_status(:ok)
        expect(chore.reload.dismissed_until).to be_nil
        expect(json.dig("chore", "dismissed")).to be(false)

        delete "/chores/items/#{chore.id}/dismiss"
        expect(response).to have_http_status(:ok)
      end
    end

    describe "GET /chores/tags" do
      it "lists what the household has filed things under, and nothing else" do
        chore.update!(tags: ["Home"])
        create(:chore, created_by_user: user, name: "Water plants", tags: ["Pets"])
        create(:chore, created_by_user: user, name: "Untagged")
        create(:chore, name: "Someone else's", tags: ["Theirs"])

        get "/chores/tags"

        expect(json["tags"]).to eq(["Home", "Pets"])
      end
    end
  end

  describe "Dailies" do
    let!(:chore_a) { create(:chore, created_by_user: user, name: "Brush") }
    let!(:chore_b) { create(:chore, created_by_user: user, name: "Vitamins") }
    let!(:chore_c) { create(:chore, created_by_user: user, name: "Floss") }

    describe "POST /chores/items/:id/dailies" do
      it "pins a chore for the current user and returns the ordered daily_ids" do
        post "/chores/items/#{chore_a.id}/dailies",
          params:  {}.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        expect(response).to have_http_status(:ok)
        expect(ChoreDaily.where(user: user, chore: chore_a)).to exist
        expect(json["daily_ids"]).to eq([chore_a.id])
      end

      it "is idempotent — re-pinning does not duplicate or change order" do
        post "/chores/items/#{chore_a.id}/dailies"
        post "/chores/items/#{chore_b.id}/dailies"
        post "/chores/items/#{chore_a.id}/dailies"
        expect(ChoreDaily.where(user: user).count).to eq(2)
        expect(json["daily_ids"]).to eq([chore_a.id, chore_b.id])
      end

      it "rejects pinning chores the viewer cannot access" do
        stranger_chore = create(:chore, name: "Not yours")
        post "/chores/items/#{stranger_chore.id}/dailies"
        expect(response).to have_http_status(:not_found).or have_http_status(:redirect)
        expect(ChoreDaily.where(user: user)).to be_empty
      end
    end

    describe "DELETE /chores/items/:id/dailies" do
      it "unpins a previously pinned chore" do
        ChoreDaily.create!(user: user, chore: chore_a, sort_order: 0)
        ChoreDaily.create!(user: user, chore: chore_b, sort_order: 1)
        delete "/chores/items/#{chore_a.id}/dailies"
        expect(response).to have_http_status(:ok)
        expect(ChoreDaily.where(user: user, chore: chore_a)).to be_empty
        expect(json["daily_ids"]).to eq([chore_b.id])
      end

      it "is a no-op when the chore was never pinned" do
        delete "/chores/items/#{chore_a.id}/dailies"
        expect(response).to have_http_status(:ok)
        expect(json["daily_ids"]).to eq([])
      end
    end

    describe "PATCH /chores/dailies/order" do
      it "reorders the viewer's pins by the supplied id list" do
        ChoreDaily.create!(user: user, chore: chore_a, sort_order: 0)
        ChoreDaily.create!(user: user, chore: chore_b, sort_order: 1)
        ChoreDaily.create!(user: user, chore: chore_c, sort_order: 2)

        patch "/chores/dailies/order",
          params:  { ids: [chore_c.id, chore_a.id, chore_b.id] }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        expect(response).to have_http_status(:ok)
        expect(json["daily_ids"]).to eq([chore_c.id, chore_a.id, chore_b.id])
      end

      it "ignores ids that don't belong to the viewer's pins" do
        ChoreDaily.create!(user: user, chore: chore_a, sort_order: 0)
        patch "/chores/dailies/order",
          params:  { ids: [chore_a.id, 99_999] }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        expect(response).to have_http_status(:ok)
        expect(json["daily_ids"]).to eq([chore_a.id])
      end
    end

    describe "hydration via /chores/sync" do
      # The unified Grid/Today shell is data-free now — daily_ids
      # arrive client-side from the /chores/sync envelope, never inline
      # in the HTML. Assert against /chores/sync directly.
      it "GET /chores/sync returns daily_ids in the viewer's pin order" do
        ChoreDaily.create!(user: user, chore: chore_b, sort_order: 0)
        ChoreDaily.create!(user: user, chore: chore_a, sort_order: 1)
        get chores_sync_path
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["daily_ids"]).to eq([chore_b.id, chore_a.id])
      end
    end
  end

  describe "bulk actions" do
    let!(:vacuum) { create(:chore, created_by_user: user, name: "Vacuum") }
    let!(:dishes) { create(:chore, created_by_user: user, name: "Dishes", tags: ["Kitchen"]) }

    def bulk(**body)
      post "/chores/bulk", params: body.to_json, headers: {
        "CONTENT_TYPE" => "application/json",
        "ACCEPT"       => "application/json",
      }
    end

    it "marks every picked chore due today" do
      bulk(op: :mark_due, ids: [vacuum.id, dishes.id])
      expect(response).to have_http_status(:ok)
      expect([vacuum.reload, dishes.reload].map(&:marked_due_at)).to all(be_present)
      expect(json["count"]).to eq(2)
      expect(json["chores"].pluck("id")).to include(vacuum.id, dishes.id)
    end

    it "makes every picked chore due on the day given" do
      day = ChoreDay.current(user) + 3
      bulk(op: :mark_due, ids: [vacuum.id, dishes.id], due_on: day.iso8601)
      expect([vacuum.reload, dishes.reload].map(&:marked_due_at)).to all(eq(ChoreDay.starts_at(day, user)))
    end

    it "completes them for somebody outside the household when nobody is named" do
      bulk(op: :complete, ids: [vacuum.id, dishes.id], credit_user_id: "")
      expect(response).to have_http_status(:ok)
      rows = ChoreCompletion.where(chore: [vacuum, dishes])
      expect(rows.map(&:anonymous)).to eq([true, true])
      expect(rows.map(&:payout_skipped)).to eq([true, true])
    end

    it "completes every picked chore for the member at the time given" do
      at = 2.days.ago.change(usec: 0)
      bulk(op: :complete, ids: [vacuum.id, dishes.id], credit_user_id: user.id, completed_at: at.iso8601)
      expect(response).to have_http_status(:ok)
      rows = ChoreCompletion.where(chore: [vacuum, dishes])
      expect(rows.map(&:user_id)).to eq([user.id, user.id])
      expect(rows.map(&:completed_at)).to all(eq(at))
    end

    it "refuses a completion credited to someone outside the household" do
      bulk(op: :complete, ids: [vacuum.id], credit_user_id: create(:user).id)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ChoreCompletion.where(chore: vacuum)).to be_empty
    end

    it "adds a group without doubling one a chore already has" do
      bulk(op: :tag, ids: [vacuum.id, dishes.id], tag: "kitchen")
      expect(vacuum.reload.tags).to eq(["kitchen"])
      expect(dishes.reload.tags).to eq(["Kitchen"])
    end

    it "takes a group off whatever its casing" do
      bulk(op: :untag, ids: [dishes.id], tag: "kitchen")
      expect(dishes.reload.tags).to eq([])
    end

    it "leaves chores the viewer cannot reach alone" do
      stranger = create(:chore, name: "Not yours")
      bulk(op: :mark_due, ids: [stranger.id])
      expect(response).to have_http_status(:unprocessable_entity)
      expect(stranger.reload.marked_due_at).to be_nil
    end
  end
end
