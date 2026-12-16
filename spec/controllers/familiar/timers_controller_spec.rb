require "rails_helper"

RSpec.describe Familiar::TimersController, type: :controller do
  let(:user) { User.me }

  before do
    sign_in user
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  around { |ex|
    Sidekiq::Testing.fake! {
      TimerFireWorker.clear
      ex.run
    }
  }

  def familiar_timer(seconds: 120, label: nil)
    Familiar::Timers.create!(user: user, seconds: seconds, label: label)
  end

  describe "GET #index" do
    it "answers anyone who can open Familiar, and refuses everyone else" do
      sign_in create(:user, id: 4)
      get :index
      expect(response).to be_successful

      sign_in create(:user)
      get :index
      expect(response).to have_http_status(:forbidden)
    end

    it "returns the Familiar page id and only Familiar timers" do
      mine = familiar_timer(label: "Tea")
      other_page = user.timer_pages.create!(slug: "work", name: "Work")
      user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: other_page)

      get :index
      body = response.parsed_body

      expect(response).to be_successful
      expect(body["page_id"]).to eq(Familiar::Timers.page_for(user).id)
      expect(body["timers"].pluck("id")).to eq([mine.id])
    end
  end

  describe "POST #create" do
    it "starts a named countdown at once, on the Familiar's page" do
      post :create, params: { seconds: 900, name: "Detroit Deep Dish" }, format: :json

      expect(response).to have_http_status(:created)
      timer = Timer.find(response.parsed_body["id"])
      expect(timer).to have_attributes(name: "Detroit Deep Dish", duration_ms: 900_000)
      expect(timer).to be_running
      expect(timer.timer_page).to eq(Familiar::Timers.page_for(user))
    end

    it "refuses a length that isn't a countdown, and anyone without Familiar" do
      expect { post :create, params: { seconds: 0 }, format: :json }.not_to change(Timer, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      sign_in create(:user)
      expect { post :create, params: { seconds: 60 }, format: :json }.not_to change(Timer, :count)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "lifecycle actions" do
    it "pauses and resumes" do
      timer = familiar_timer

      post :pause, params: { id: timer.id }
      expect(response).to be_successful
      expect(timer.reload.paused?).to be(true)

      post :resume, params: { id: timer.id }
      expect(timer.reload.running?).to be(true)
    end

    it "confirms a fired timer, clearing the fired state" do
      timer = familiar_timer
      timer.update!(fired_at: Time.current)

      post :confirm, params: { id: timer.id }
      expect(response).to be_successful
      expect(timer.reload.fired_at).to be_nil
    end

    it "changes the time left, keeping the length it was started at" do
      timer = familiar_timer(seconds: 900)

      freeze_time do
        post :remaining, params: { id: timer.id, seconds: 1200 }

        expect(response).to be_successful
        expect(response.parsed_body["duration_ms"]).to eq(900_000)
        expect(timer.reload.end_at).to eq(Time.current + 20.minutes)
      end
      expect(MonitorChannel).to have_received(:broadcast_to).with(
        user, hash_including(data: hash_including(reason: :adjusted)),
      )

      post :remaining, params: { id: timer.id, seconds: 0 }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "archives on destroy" do
      timer = familiar_timer

      delete :destroy, params: { id: timer.id }
      expect(response).to have_http_status(:no_content)
      expect(timer.reload.archived_at).to be_present
    end
  end

  describe "a rotation" do
    let(:convo) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }

    before { allow(WebPushNotifications).to receive(:send_to_familiar) }

    def rotation
      Familiar::RotationTimer.start!(
        user:         user,
        key:          "laundry",
        label:        "Rotate Laundry",
        seconds:      4500,
        again:        "Rotated",
        follow_up:    { item: "Fold Laundry", list: "TODO" },
        conversation: convo,
      )
    end

    it "carries what its card would offer, so the chip can offer it early" do
      get :index

      expect(response.parsed_body["timers"]).to be_empty
      rotation
      get :index

      expect(response.parsed_body["timers"].sole["rotation"]).to eq(
        "again" => "Rotated", "item" => "Fold Laundry", "list" => "TODO",
      )
    end

    it "is answered from the countdown" do
      timer = rotation

      post :answer, params: { id: timer.id, choice: "skip" }

      expect(response.parsed_body["choice"]).to eq("skip")
      expect(timer.reload.archived_at).to be_present
    end

    it "refuses an answer it doesn't offer" do
      post :answer, params: { id: rotation.id, choice: "maybe" }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "leaves the card up when the ringing chip is dismissed" do
      timer = rotation
      Familiar::RotationTimer.on_fired(timer, convo)

      delete :destroy, params: { id: timer.id }

      expect(ConversationAction.where(talent_name: Familiar::RotationTimer::TALENT_NAME).sole).to be_pending
    end
  end

  describe "scoping" do
    it "404s for a timer that isn't on the Familiar page" do
      other_page = user.timer_pages.create!(slug: "work", name: "Work")
      board_timer = user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: other_page)

      post :pause, params: { id: board_timer.id }
      # Not found → the app redirects rather than pausing a non-Familiar timer.
      expect(response).not_to be_successful
      expect(board_timer.reload.paused?).to be(false)
    end
  end
end
