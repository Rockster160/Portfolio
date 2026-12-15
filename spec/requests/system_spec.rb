require "rails_helper"

# The /system index and the smaller pages behind it. Everything here is behind
# MeConstraint, so it only ever loads for the owner.
RSpec.describe "System pages", type: :request do
  let(:user) { User.me }

  before do
    user.update!(password: "password123", password_confirmation: "password123")
    sign_in(user)
  end

  # The blip counts the chases owed; the number itself is JobNote's business
  # and is covered there. What matters here is that the page can work it out
  # and render it.
  it "links its pages from cards, with a blip for follow-ups outstanding", :aggregate_failures do
    job = JobApplication.create!(user: user, company: "Acme")
    job.notes.create!(body: "Chase", follow_up_at: 2.days.ago)

    get system_path

    expect(response).to have_http_status(:ok)
    hrefs = response.body.scan(/<a class="system-card[^"]*" href="([^"]+)">/).flatten
    expect(hrefs).to include(interviews_path, system_expressions_path, system_errors_path)
    expect(response.body).to include("system-card-blip")
  end

  describe "the Expression Lab" do
    it "renders every companion, its mood values, and the vibe slider data", :aggregate_failures do
      get system_expressions_path

      expect(response).to have_http_status(:ok)
      Familiar::Faces.index.each_key do |theme|
        expect(response.body).to include(Familiar::Themes.name_for(theme)),
          "#{theme} is missing from the lab"
      end

      # Pick a real row off the constant rather than hardcoding one, so this stays
      # true as the tables change.
      theme, faces = Familiar::Faces.index.first
      name, vals   = faces.first
      expect(response.body).to include(name.to_s.tr("_", " "))
      Familiar::Faces::AXES.each do |axis|
        expect(response.body).to include(format("%.2f", vals[axis].to_f)),
          "#{theme}/#{name} #{axis} value is not shown"
      end

      raw = response.body[/data-exlab-vibe-data="([^"]*)"/, 1]
      vibe = JSON.parse(CGI.unescapeHTML(raw))
      expect(vibe["softness"]).to eq(Familiar::Faces::SOFTNESS)
      expect(vibe["pets"]["bloom"]["pounce"]).to include("play" => 0.85, "reach" => 0.17)
      expect(vibe["pets"]["bloom"]["hiding"]["url"]).to include("face_hiding")
    end
  end

  # Building a feature request from its row. Listing, counting and resolving
  # them is the controller spec's.
  describe "building a feature request" do
    let!(:feature_request) {
      FeatureRequest.create!(user: user, title: "Repeating timers", body: "Every 30 minutes, a 10 minute break.")
    }

    before { allow(FeatureBuildStartWorker).to receive(:perform_async) }

    it "offers a build on a request that's still wanted, not on a declined one" do
      declined = FeatureRequest.create!(user: user, title: "Dark mode", body: "No.", status: :declined)

      get system_feature_requests_path

      expect(response.body).to include("fr-btn fr-btn-build", system_feature_request_build_path(feature_request))
      expect(response.body).not_to include(system_feature_request_build_path(declined))
    end

    it "starts a build with the notes, and shows it on the row instead of the button" do
      post system_feature_request_build_path(feature_request), params: { notes: "Keep it in Arcana" }

      build = feature_request.reload.latest_build
      expect(build.request).to include("Repeating timers", "Notes: Keep it in Arcana")
      expect(feature_request).to be_status_planned
      expect(response).to redirect_to(system_feature_requests_path(anchor: "fr-#{feature_request.id}"))

      build.update!(status: :running, rc_url: "https://claude.ai/code/session_abc", planned_at: Time.current)
      FeatureBuilder.report_sessions!(machine: :mini, sessions: [
        { "build_id" => build.id, "kind" => "builder", "working" => true },
      ])
      get system_feature_requests_path

      expect(response.body).to include("building", "https://claude.ai/code/session_abc")
      expect(response.body).not_to include("fr-btn fr-btn-build")
    end

    it "starts a build with the images attached to the notes" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new("png"), filename: "mock.png", content_type: "image/png",
      )

      post system_feature_request_build_path(feature_request), params: {
        notes:                 "Like this",
        attachment_signed_ids: [blob.signed_id],
      }

      expect(feature_request.reload.latest_build.images.map(&:blob)).to eq([blob])
    end

    it "doesn't start a second build" do
      post system_feature_request_build_path(feature_request)
      post system_feature_request_build_path(feature_request)

      expect(feature_request.feature_builds.count).to eq(1)
      expect(flash[:notice]).to include("can't be built")
    end
  end
end
