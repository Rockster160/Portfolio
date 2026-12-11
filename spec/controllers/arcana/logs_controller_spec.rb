require "rails_helper"

RSpec.describe Arcana::LogsController, type: :controller do
  let(:user) { FactoryBot.create(:user, phone: "5550000001") }
  let(:other_user) { FactoryBot.create(:user, phone: "5550000002") }
  let!(:spell_a) { Spell.create!(user: user, name: "Looper", attunement: "incant:foo", code: "// noop", enabled: true) }
  let!(:spell_b) { Spell.create!(user: user, name: "Steady", attunement: "incant:bar", code: "// noop", enabled: true) }

  before { sign_in user }

  describe "GET #dashboard" do
    render_views
    let(:now) { Time.current }

    before do
      # spell_a: 5 rapid-fire cast logs (1s apart)
      5.times do |i|
        CastLog.create!(
          user: user, spell: spell_a, status: :success, auth_type: :invoke,
          started_at: now - (5 - i).seconds,
          finished_at: now - (5 - i).seconds + 0.1
        )
      end
      # spell_b: 2 well-spaced cast logs (5 minutes apart)
      CastLog.create!(
        user: user, spell: spell_b, status: :success, auth_type: :invoke,
        started_at: now - 10.minutes, finished_at: now - 10.minutes + 0.5
      )
      CastLog.create!(
        user: user, spell: spell_b, status: :failed, auth_type: :invoke,
        started_at: now - 5.minutes, finished_at: now - 5.minutes + 0.5,
        payload: CastLogPayload.create!(ctx: { error: "boom" })
      )
      # other_user: should be excluded
      CastLog.create!(
        user: other_user, spell: nil, status: :success, auth_type: :invoke,
        started_at: now - 1.minute, finished_at: now
      )
    end

    def ivar(name) = controller.instance_variable_get(name)

    it "summarises the current user's cast logs: totals, offenders, failures, histogram", :aggregate_failures do
      get :dashboard

      expect(response).to be_successful
      expect(response.body).to include("histogram-data")
      expect(ivar(:@total_count)).to eq(7)
      offenders = ivar(:@top_offenders)
      expect(offenders.first.spell_id).to eq(spell_a.id)
      expect(offenders.first.cast_log_count.to_i).to eq(5)
      expect(offenders.find { |r| r.spell_id == spell_b.id }.failed_count.to_i).to eq(1)
      expect(ivar(:@histogram).pluck("bucket").uniq).not_to be_empty
    end

    it "detects rapid-fire patterns and leaves well-spaced spells out", :aggregate_failures do
      get :dashboard, params: { rapid_threshold: 10 }
      rapid = ivar(:@rapid_fire)
      spell_a_row = rapid.find { |r| r["spell_id"] == spell_a.id }
      expect(spell_a_row["rapid_count"].to_i).to eq(4)
      expect(spell_a_row["min_gap"].to_f).to be_within(0.1).of(1.0)
      expect(rapid.find { |r| r["spell_id"] == spell_b.id }).to be_nil
    end

    it "honors the window parameter, defaulting to 1h for unknown windows" do
      get :dashboard, params: { window: "7d" }
      expect(ivar(:@window_key)).to eq("7d")
      expect(ivar(:@bucket_seconds)).to eq(3600)

      get :dashboard, params: { window: "999d" }
      expect(ivar(:@window_key)).to eq("1h")
    end

    context "when scoped to a single spell" do
      it "scopes counts, breakdowns and rapid-fire to that spell and skips offenders", :aggregate_failures do
        get :dashboard, params: { spell_id: spell_a.id, rapid_threshold: 10 }

        expect(ivar(:@spell)).to eq(spell_a)
        expect(ivar(:@total_count)).to eq(5)
        expect(ivar(:@auth_breakdown)[CastLog.auth_types[:invoke]]).to eq(5)
        expect(ivar(:@top_offenders)).to eq([])
        expect(ivar(:@rapid_fire).pluck("spell_id").uniq).to eq([spell_a.id])
        expect(response.body).to include("Looper")
      end

      it "breaks down status and filters the histogram to the spell", :aggregate_failures do
        get :dashboard, params: { spell_id: spell_b.id }

        breakdown = ivar(:@status_breakdown)
        expect(breakdown[CastLog.statuses[:success]]).to eq(1)
        expect(breakdown[CastLog.statuses[:failed]]).to eq(1)
        statuses = ivar(:@histogram).map { |r| r["status"].to_i }.uniq.sort
        expect(statuses).to eq([CastLog.statuses[:success], CastLog.statuses[:failed]].sort)
      end

      it "rejects access to a spell the user does not have access to" do
        other_spell = Spell.create!(user: other_user, name: "Other", attunement: "incant:x", code: "// noop", enabled: true)
        get :dashboard, params: { spell_id: other_spell.id }
        expect(response).not_to be_successful
      end
    end

    context "when admin views scope=all" do
      let(:admin) { FactoryBot.create(:user, phone: "5550000099", role: :admin) }
      before { sign_in admin }

      it "includes other users' cast logs, spells and owners", :aggregate_failures do
        get :dashboard, params: { scope: "all" }
        expect(ivar(:@view_scope)).to eq(:all)
        expect(ivar(:@total_count)).to eq(8)
        expect(ivar(:@top_offenders).map(&:spell_id)).to include(spell_a.id, spell_b.id)
        expect(ivar(:@user_lookup)[user.id]).to eq(user)
      end

      it "allows drilling into a spell the admin does not own" do
        get :dashboard, params: { scope: "all", spell_id: spell_a.id }
        expect(response).to be_successful
        expect(ivar(:@spell)).to eq(spell_a)
      end
    end

    context "when non-admin passes scope=all" do
      it "ignores the param and stays scoped to the current user" do
        get :dashboard, params: { scope: "all" }
        expect(ivar(:@view_scope)).to eq(:mine)
        expect(ivar(:@total_count)).to eq(7)
      end
    end
  end
end
