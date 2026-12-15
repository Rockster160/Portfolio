require "rails_helper"

# The mail pages: reading one, its attachments, composing and sending, and
# changing many at once.
RSpec.describe "Emails", type: :request do
  # The list view paints a paperclip off `has_attachments`, and opening the
  # message showed the words only - `to_html` is the body, and a file that arrived
  # with the mail has no URL anywhere. It exists inside the message and nowhere
  # else, so nothing but this reaches it.
  describe "attachments" do
    let(:user) { create(:user, role: :admin) }

    # A PDF the mail was sent to deliver and a one-pixel PNG in the signature,
    # which between them are nearly all of the real traffic.
    let(:pdf) { "%PDF-1.4 interview guide" }
    let(:ics) { "BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:Screening\nEND:VEVENT\nEND:VCALENDAR" }
    let(:png_b64) {
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
    }

    # The real shape, which is the part that matters: the words are a
    # multipart/alternative NESTED inside a multipart/mixed, and the files sit
    # beside that branch rather than next to the text.
    def rfc822(with_attachments: true)
      files = [
        "--mixed42",
        "Content-Type: application/pdf; name=\"Interview_Guide.pdf\"",
        "Content-Disposition: attachment; filename=\"Interview_Guide.pdf\"",
        "Content-Transfer-Encoding: base64",
        "",
        Base64.strict_encode64(pdf),
        "--mixed42",
        "Content-Type: image/png; name=\"logo.png\"",
        "Content-Disposition: attachment; filename=\"logo.png\"",
        "Content-Transfer-Encoding: base64",
        "",
        png_b64,
        "--mixed42",
        "Content-Type: text/calendar; charset=UTF-8; name=\"invite.ics\"",
        "Content-Disposition: attachment; filename=\"invite.ics\"",
        "",
        ics,
      ]

      [
        "Date: Mon, 6 Oct 2026 16:45:57 -0600",
        "Subject: Your recruiter screening is set!",
        "From: no-reply@gh-mail.example.com",
        "To: #{user.email}",
        "Message-ID: <attach-#{SecureRandom.hex(4)}@example.com>",
        "MIME-Version: 1.0",
        "Content-Type: multipart/mixed; boundary=\"mixed42\"",
        "",
        "--mixed42",
        "Content-Type: multipart/alternative; boundary=\"alt42\"",
        "",
        "--alt42",
        "Content-Type: text/plain; charset=UTF-8",
        "",
        "Your screening is set.",
        "--alt42",
        "Content-Type: text/html; charset=UTF-8",
        "",
        "<p>Your screening is set.</p>",
        "--alt42--",
        *(files if with_attachments),
        "--mixed42--",
        "",
      ].compact.join("\n")
    end

    def store(**opts)
      Emails::StoreRaw.call(user: user, raw: rfc822(**opts), direction: :inbound)
    end

    before { sign_in(user) }

    describe "GET /emails/:id" do
      it "lists every file the message came with" do
        email = store

        get email_path(email)

        expect(response.body).to include("Interview_Guide.pdf")
        expect(response.body).to include("logo.png")
        expect(response.body).to include("invite.ics")
        expect(response.body).to include(attachment_email_path(email, 0))
      end

      it "says nothing at all when the message came with none" do
        email = store(with_attachments: false)

        get email_path(email)

        expect(response.body).not_to include("email-attachments")
      end
    end

    describe "GET /emails/:id/attachments/:index" do
      # Anything the browser can draw opens where it was asked for. Everything
      # else downloads - a calendar invite in particular, which is only any use
      # once it reaches the calendar.
      it "hands over the file itself, inline when the browser can draw it", :aggregate_failures do
        email = store

        get attachment_email_path(email, 0)
        expect(response.body).to eq(pdf)
        expect(response.headers["Content-Type"]).to include("application/pdf")
        expect(response.headers["Content-Disposition"]).to include("Interview_Guide.pdf")
        expect(response.headers["Content-Disposition"]).to start_with("inline")

        get attachment_email_path(email, 1)
        expect(response.headers["Content-Disposition"]).to start_with("inline")
        expect(response.body.bytesize).to eq(Base64.decode64(png_b64).bytesize)

        get attachment_email_path(email, 2)
        expect(response.headers["Content-Disposition"]).to start_with("attachment")
        expect(response.body).to eq(ics)
      end

      # Ruby reads a negative index from the END of the array, so a hand-typed
      # -1 would hand over the last file rather than nothing.
      it "redirects back for a position that isn't there, negative included" do
        email = store

        [7, -1].each do |index|
          get attachment_email_path(email, index)

          expect(response).to redirect_to(email_path(email))
        end
      end

      it "is nobody else's to read" do
        other = create(:user, role: :admin)
        theirs = Emails::StoreRaw.call(user: other, raw: rfc822, direction: :inbound)

        get attachment_email_path(theirs, 0)

        # ApplicationController rescues RecordNotFound into a redirect, so the
        # thing worth pinning is that the bytes do not come back.
        expect(response).to have_http_status(:redirect)
        expect(response.body).not_to include("interview guide")
      end
    end
  end

  # Composing and sending mail, end to end through Emails::Compose.
  describe "composing" do
    let(:user) { create(:user, role: :admin) }

    # An inbound message; when "our" address is NOT a registered domain the reply
    # has to fall back to the house address.
    def inbound_from(sender_name:, sender_address:, our_address:, subject: "Next steps")
      raw = [
        "Date: Mon, 6 Oct 2026 16:45:57 -0600",
        "Subject: #{subject}",
        "From: #{sender_name} <#{sender_address}>",
        "To: #{our_address}",
        "Message-ID: <reply-#{SecureRandom.hex(4)}@example.com>",
        "MIME-Version: 1.0",
        "Content-Type: text/html; charset=UTF-8",
        "",
        "<p>Looking forward to it.</p>",
      ].join("\n")
      Emails::StoreRaw.call(user: user, raw: raw, direction: :inbound)
    end

    before do
      ActionMailer::Base.deliveries.clear
      sign_in(user)
    end

    describe "GET /emails/new" do
      it "renders the compose form instead of raising" do
        get new_email_path

        expect(response).to have_http_status(:ok)
      end

      it "prefills a reply with the sender as recipient, an RE: subject, and a registered From" do
        email = inbound_from(
          sender_name:    "Neighbor Scheduler",
          sender_address: "scheduler@neighbor.com",
          our_address:    "rocco11nicholls@gmail.com",
          subject:        "Next steps with Neighbor!",
        )

        get new_email_path(email: email.reply_defaults)

        expect(response).to have_http_status(:ok)
        # The sender becomes the To; the Gmail box we received on is not a domain
        # we can send from, so From falls back to the house address.
        expect(response.body).to include("scheduler@neighbor.com")
        expect(response.body).to include('value="RE: Next steps with Neighbor!"')
        expect(response.body).to include('value="contact"')
      end

      # Keys arrive both ways: a row just created still holds the Ruby hash it
      # was assigned, where one read back out of the column has string keys.
      it "prefills From with the box the mail came to, on a row read back out of the database" do
        email = inbound_from(
          sender_name:    "Erin McDonald",
          sender_address: "erin@acme.test",
          our_address:    "rocco@ardesian.com",
        )

        get new_email_path(email: Email.find(email.id).reply_defaults)

        expect(response.body).to include('value="rocco"')
      end
    end

    describe "POST /emails" do
      let(:valid_params) {
        {
          email: {
            from_user:   "rocco",
            from_domain: "ardesian.com",
            to:          "boss@example.com, team@example.com",
            subject:     "Status update",
            html_body:   "<p>All shipped.</p>",
          },
        }
      }

      it "sends the mail and files an outbound copy" do
        expect { post emails_path, params: valid_params }
          .to change { user.emails.outbound.count }.by(1)

        expect(response).to redirect_to(emails_path)

        delivery = ActionMailer::Base.deliveries.last
        expect(delivery.from).to eq(["rocco@ardesian.com"])
        expect(delivery.to).to contain_exactly("boss@example.com", "team@example.com")
        expect(delivery.subject).to eq("Status update")
        expect(delivery.body.to_s).to include("All shipped.")

        sent = user.emails.outbound.order(:created_at).last
        expect(sent.from_display).to include("rocco@ardesian.com")
        expect(sent.to_display).to include("boss@example.com").and include("team@example.com")
      end

      it "carries an attached file into the sent message" do
        file = Rack::Test::UploadedFile.new(
          StringIO.new("%PDF-1.4 offer letter"), "application/pdf", original_filename: "offer.pdf"
        )
        params = valid_params.deep_merge(email: { tempfiles: [file] })

        post emails_path, params: params

        expect(response).to redirect_to(emails_path)
        delivery = ActionMailer::Base.deliveries.last
        expect(delivery.attachments.map(&:filename)).to include("offer.pdf")
        expect(delivery.attachments.first.read).to eq("%PDF-1.4 offer letter")
      end

      it "refuses a domain we do not control, sending nothing" do
        params = valid_params.deep_merge(email: { from_domain: "gmail.com" })

        expect { post emails_path, params: params }.not_to(change(::Email, :count))

        expect(response).to have_http_status(:unprocessable_entity)
        expect(ActionMailer::Base.deliveries).to be_empty
      end

      it "refuses a draft with no valid recipient, sending nothing" do
        params = valid_params.deep_merge(email: { to: "not-an-address" })

        expect { post emails_path, params: params }.not_to(change(::Email, :count))

        expect(response).to have_http_status(:unprocessable_entity)
        expect(ActionMailer::Base.deliveries).to be_empty
      end
    end
  end

  describe "batch changes" do
    let(:user) { create(:user, role: :admin) }
    let(:other_user) { create(:user) }

    def email!(owner: user, **attrs)
      Email.create!(
        user:               owner,
        mail_id:            "rb-#{SecureRandom.hex(4)}",
        timestamp:          1.day.ago,
        direction:          :inbound,
        inbound_mailboxes:  [{ address: "rocco@rdjn.com" }],
        outbound_mailboxes: [{ address: "a@b.com" }],
        subject:            "Hello",
        blurb:              "",
        **attrs,
      )
    end

    before { sign_in(user) }

    it "applies to the ids sent, and never to someone else's" do
      mine = email!
      left = email!
      theirs = email!(owner: other_user)

      post batch_emails_path, params: { operation: :read, ids: [mine.id, theirs.id] }, as: :json

      expect(response.parsed_body["count"]).to eq(1)
      expect(mine.reload).to be_read
      expect(left.reload).not_to be_read
      expect(theirs.reload).not_to be_read
    end

    it "applies to everything the search matches with all" do
      tagged = email!(outbound_mailboxes: [{ address: "orders@amazon.com" }])
      untouched = email!

      post batch_emails_path, params: { operation: :add_tags, tags: "Receipts", all: true, q: "from:amazon.com" },
        as: :json

      expect(tagged.reload.tags).to eq(["Receipts"])
      expect(untouched.reload.tags).to eq([])
    end

    it "refuses an unknown operation" do
      post batch_emails_path, params: { operation: :destroy, ids: [email!.id] }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "lists search results" do
      email!(subject: "Match me")

      get emails_path, params: { q: "in:all subject:match" }

      expect(response.body).to include("Match me")
    end

    it "saves tags and the read flag from a single email" do
      email = email!

      patch email_path(email), params: { email: { tag_list: "a, b", read: "true" } }

      expect(email.reload.tags).to eq(["a", "b"])
      expect(email).to be_read
    end

    it "unarchives from a form param" do
      email = email!(archived_at: 1.hour.ago)

      patch email_path(email), params: { email: { archived: "false" } }

      expect(email.reload).not_to be_archived
    end
  end
end
