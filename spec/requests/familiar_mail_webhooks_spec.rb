require "rails_helper"

# Mail the Mac watcher hands over: one event done to a mail in Mail.app, and
# a reply from an actual person about a job.
RSpec.describe "Familiar mail webhooks", type: :request do
  # Something done to a mail in Mail.app that only the Mac can see. Rails keeps
  # the mail and invokes `mail`; what the event turns into is a spell's.
  describe "POST /webhooks/familiar/mail" do
    let!(:user) { create(:user) }
    let(:raw) {
      [
        "From: Cordelia Vance <cordelia@icapital.com>",
        "To: Rocco Nicholls <rocco@example.com>",
        "Subject: Contract to sign",
        "Message-ID: <contract-1@icapital.com>",
        "Date: #{1.day.ago.rfc2822}",
        "Content-Type: text/plain; charset=UTF-8",
        "",
        "Please sign by Friday.\n",
      ].join("\n")
    }

    before do
      allow(MacAgent).to receive(:valid_secret?).and_return(true)
      user.spells.create!(
        name:       "Flagged Mail Attunement",
        attunement: "mail:action::flagged",
        enabled:    true,
        code:       "d = Universal.input_data()::Hash\n",
      )
    end

    def fired = user.cast_logs.where(invoked_scope: :mail).map(&:input_data)

    def post_mail(**overrides)
      post "/webhooks/familiar/mail", params: {
        user_id: user.id,
        event:   :flagged,
        raw_b64: Base64.encode64(raw),
      }.merge(overrides)
    end

    it "refuses without the shared secret" do
      allow(MacAgent).to receive(:valid_secret?).and_return(false)

      post_mail

      expect(response).to have_http_status(:unauthorized)
      expect(user.emails.count).to be_zero
      expect(fired).to be_empty
    end

    it "keeps the mail and invokes with a link to it", :aggregate_failures do
      post_mail

      email = user.emails.order(:id).last
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["email_id"]).to eq(email.id)
      expect(email.mail_blob).to be_attached
      expect(fired).to contain_exactly(
        hash_including(
          "action"  => "flagged",
          "id"      => email.id,
          "subject" => "Contract to sign",
          "from"    => "Cordelia Vance <cordelia@icapital.com>",
          "url"     => "http://localhost:3141/emails/#{email.id}",
        ),
      )
    end

    it "reuses the row for a mail Ardesian already has" do
      post_mail
      post_mail

      expect(user.emails.where(mail_id: "contract-1@icapital.com").count).to eq(1)
      expect(fired.size).to eq(2)
    end

    it "names a subjectless mail rather than leaving it blank" do
      post_mail(raw_b64: Base64.encode64(raw.sub("Subject: Contract to sign\n", "")))

      expect(fired).to contain_exactly(hash_including("subject" => "(no subject)"))
    end

    it "fires nothing when there is no mail to keep" do
      post_mail(raw_b64: "")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(fired).to be_empty
    end
  end

  # The Mac watcher reads the personal Gmail, where the replies from actual people
  # arrive. It hands over its VERDICT rather than a finished message, because
  # whether the company is already on the interview hearth is the one thing that
  # side cannot know.
  describe "POST /webhooks/familiar/job_mail" do
    let!(:user) { create(:user) }
    let!(:conversation) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }
    let(:arrived) { 2.hours.ago.change(usec: 0) }

    let(:payload) {
      {
        user_id:     user.id,
        card:        "📬 Interview confirmed",
        company:     "iCapital, Inc.",
        kind:        "interview confirmation",
        headline:    "Interview confirmed for Sep 24",
        occurred_at: arrived.iso8601,
        metadata:    { sender: "cordelia@icapital.com", subject: "Zoom Interview Confirmation" }.to_json,
      }
    }

    before do
      allow(FamiliarDeliverWorker).to receive(:perform_async)
      allow(MacAgent).to receive(:valid_secret?).and_return(true)
    end

    def post_mail(**overrides)
      post "/webhooks/familiar/job_mail", params: payload.merge(overrides)
    end

    it "refuses without the shared secret" do
      allow(MacAgent).to receive(:valid_secret?).and_return(false)

      post_mail

      expect(response).to have_http_status(:unauthorized)
      expect(user.messages.count).to be_zero
    end

    context "when the company is on the hearth" do
      let!(:job) { user.job_applications.create!(company: "iCapital", role: "Full Stack Engineer") }

      it "speaks an offer carrying the mail's own arrival time" do
        post_mail

        expect(response).to have_http_status(:created)
        message = user.messages.order(:id).last
        expect(message.body).to include("iCapital")
        # In THEIR wall clock, which is the form the talent's :iso_time args are
        # documented to take — the controller wraps the request in their zone.
        local = arrived.in_time_zone(user.timezone).iso8601
        expect(message.body).to include("add_job_note with occurred_at #{local}")
        expect(message.body).not_to include("📬 Interview confirmed")
        expect(message.metadata["job_application_id"]).to eq(job.id)
      end
    end

    it "carries the message body the watcher read off disk" do
      user.job_applications.create!(company: "iCapital")

      post_mail(body: "Hi Rocco,\n\nWe'd like to schedule a Zoom.\n\nCordelia")

      body = user.messages.order(:id).last.body
      expect(body).to include("We'd like to schedule a Zoom.")
    end

    # A recruiter's first contact has no row yet — so the suggestion is to make
    # one, not to show a card and stop.
    it "proposes tracking the company when nothing matches" do
      post_mail

      expect(response).to have_http_status(:created)
      body = user.messages.order(:id).last.body
      expect(body).to include("CALL add_job_application")
    end

    it "falls back to the card when no company was named, keeping the watcher's metadata" do
      post_mail(company: "")

      message = user.messages.order(:id).last
      expect(message.body).to eq("📬 Interview confirmed")
      metadata = message.metadata
      expect(metadata["source"]).to eq("job_mail_watcher")
      expect(metadata["kind"]).to eq("system")
      expect(metadata["subject"]).to eq("Zoom Interview Confirmation")
    end

    # The mail itself, kept the way domain mail is. Until this existed, a beat
    # logged off Gmail had no date but the one it was told, no sender, and nothing
    # to link back to — strictly poorer than the same beat logged off ardesian.
    describe "the mail itself" do
      let!(:job) { user.job_applications.create!(company: "iCapital") }
      let(:raw) {
        [
          "From: Cordelia Vance <cordelia@icapital.com>",
          "To: Rocco Nicholls <rocco@example.com>",
          "Subject: Zoom Interview Confirmation",
          "Message-ID: <zoom-1@icapital.com>",
          "Date: #{arrived.rfc2822}",
          "Content-Type: text/plain; charset=UTF-8",
          "",
          "Hi Rocco,\n\nWe'd like to schedule a Zoom.\n\nCordelia\n",
        ].join("\n")
      }

      # Stamping the watcher's verdict is what stops the app triaging it a second
      # time and what puts it in front of the job_search context section.
      it "keeps a row with the mail on it, hands the seed its id and link, and stamps the verdict", :aggregate_failures do
        post_mail(raw_b64: Base64.encode64(raw))

        email = user.emails.order(:id).last
        expect(email.mail_id).to eq("zoom-1@icapital.com")
        expect(email.mail_blob).to be_attached
        body = user.messages.order(:id).last.body
        expect(body).to include("Email id: #{email.id}")
        expect(body).to include("/emails/#{email.id}")
        expect(Email.job_mail).to include(email)
        expect(email.job_triage[:company]).to eq("iCapital, Inc.")
      end

      it "files one they sent as outbound" do
        post_mail(raw_b64: Base64.encode64(raw), outgoing: "1")

        expect(user.emails.order(:id).last).to be_outbound
      end

      # Mail announced without its paperwork is worth far more than mail not
      # announced, so no raw copy simply means no row.
      it "still speaks the offer when no raw copy came with it" do
        post_mail

        expect(user.emails.count).to be_zero
        expect(user.messages.order(:id).last.body).to include("CALL add_job_note")
      end
    end

    it "rejects a body with no card to fall back on" do
      post_mail(card: "")

      expect(response).to have_http_status(:bad_request)
    end
  end
end
