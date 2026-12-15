require "rails_helper"

# A beat on an application's timeline. A `scheduled` beat is the booking, so it
# carries the time and lands on the calendar; everything else is dated when it
# happened.
RSpec.describe "add_job_note talent" do
  let(:user) { create(:user) }
  let(:conversation) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let(:ctx) { Familiar::TalentContext.new(user, conversation: conversation) }
  let(:talent) { Familiar::Talents[:add_job_note] }
  let!(:job) { user.job_applications.create!(company: "ApartmentIQ") }
  let(:at) { 2.days.from_now.change(hour: 14, min: 0, sec: 0, usec: 0) }

  def confirm(**payload)
    talent[:confirm].call({ company: "ApartmentIQ" }.merge(payload), ctx)
  end

  def execute(**payload)
    talent[:execute].call(confirm(**payload)[:resolved], ctx)
  end

  describe "logging a beat" do
    it "finds a fuzzily-named company, including a settled one", :aggregate_failures do
      user.job_applications.create!(company: "CSC Generation")
      user.job_applications.create!(company: "Corporate Talents", status: :rejected)

      result = execute(company: "CSC Generation, Inc.", note: "They want to book a call", tag: :heard_back)
      expect(result[:company]).to eq("CSC Generation")
      expect(JobNote.last.tag).to eq("heard_back")
      # Only the one descriptor when nothing was settled.
      expect(result[:reverts].length).to eq(1)

      result = execute(company: "Corporate Talents", note: "no reason given", tag: :note)
      expect(result[:company]).to eq("Corporate Talents")
      expect(result[:status]).to eq("rejected")
    end

    it "refuses a company not on the board, an empty note, or an email that isn't theirs", :aggregate_failures do
      expect { confirm(company: "Wayfarer Labs", note: "hi", tag: :note) }.to raise_error(RuntimeError)
      expect { confirm(note: "  ", tag: :note) }.to raise_error(RuntimeError)
      expect { confirm(note: "x", tag: :note, email_id: 0) }.to raise_error(RuntimeError)
      expect(JobNote.count).to be_zero
    end

    it "stamps the note from the email and marks the email logged", :aggregate_failures do
      email = user.emails.create!(
        direction:  :inbound,
        mail_id:    "beat-1",
        subject:    "We received your application",
        blurb:      "Thanks for applying.",
        timestamp:  3.days.ago,
        job_triage: { job: true, kind: "application status", company: "ApartmentIQ" },
      )

      result = execute(note: "Application received", tag: :heard_back, email_id: email.id)

      note = JobNote.last
      expect(note.occurred_at.to_date).to eq(3.days.ago.to_date)
      expect(note.source).to eq("Email")
      expect(note.url).to include("/emails/#{email.id}")
      expect(email.reload.job_triage[:job_note_id]).to eq(note.id)
      expect(result[:settled]).to be(false)
    end

    # JobNote#settle_application bails on destroy, so dispelling the note alone
    # would take the row away and leave the application marked rejected.
    it "closes the application on a settling tag, and puts the status back on dispel", :aggregate_failures do
      result = execute(note: "No thanks", tag: :rejected)

      expect(result[:settled]).to be(true)
      expect(job.reload.status).to eq("rejected")

      result[:reverts].each { |rv| Familiar::Reverter.call(rv) }

      expect(JobNote.count).to be_zero
      expect(job.reload.status).to eq("active")
    end
  end

  describe "a booked interview" do
    it "puts the appointment on the calendar as a timed event, for the mail's own length" do
      execute(tag: :scheduled, follow_up_at: at, duration_minutes: 20, note: "Phone screen.")
      note = job.notes.last

      expect(note.duration_minutes).to eq(20)
      expect(note.follow_up_item.kind).to eq("event")
      expect(note.follow_up_item.start_at).to eq(at)
      expect(note.follow_up_item.end_at).to eq(at + 20.minutes)
    end

    # The whole failure: a Scheduled row that claims an interview and cannot say
    # when, which writes nothing to the agenda and says nothing about it.
    it "refuses to book one with no time" do
      expect {
        confirm(tag: :scheduled, note: "Interview on Thursday at 2pm.")
      }.to raise_error(/needs its time/)
    end

    it "still books an hour when the mail never said" do
      execute(tag: :scheduled, follow_up_at: at)

      expect(job.notes.last.follow_up_item.end_at).to eq(at + 60.minutes)
    end

    # The invite and the confirmation are two separate mails, so each is its own
    # turn and no merge_key can see the other. Left alone, the appointment lands
    # on the agenda twice.
    it "files a second booking at the same minute as a plain note" do
      execute(tag: :scheduled, follow_up_at: at, note: "The invite.")
      resolved = confirm(tag: :scheduled, follow_up_at: at, note: "The confirmation.")[:resolved]

      expect(resolved).to include(tag: :note, follow_up_at: nil)
    end

    # A different time is a reschedule, not a duplicate.
    it "allows one that moved" do
      execute(tag: :scheduled, follow_up_at: at, note: "The invite.")

      expect {
        confirm(tag: :scheduled, follow_up_at: at + 1.day, note: "Moved.")
      }.not_to raise_error
    end
  end

  # Only `scheduled` reaches the calendar, so an interview still being arranged
  # is a booking and not a conversation that happened.
  describe "an interview that has not happened yet" do
    it "refuses a time on it, because that is the booking" do
      expect {
        confirm(tag: :interview, follow_up_at: at, note: "Video interview.")
      }.to raise_error(/takes no follow_up_at/)
    end

    it "refuses one dated ahead of now" do
      expect {
        confirm(tag: :interview, occurred_at: 2.days.from_now, note: "Video interview.")
      }.to raise_error(/still ahead/)
    end

    # The beat it should have been. Same mail, the tag that books.
    it "takes the booking as scheduled" do
      execute(tag: :scheduled, follow_up_at: at, duration_minutes: 45, note: "Video interview.")
      note = job.notes.last

      expect(note.tag).to eq("scheduled")
      expect(note.follow_up_item.kind).to eq("event")
    end

    # An interview that really did happen is still ordinary: no time on it, and
    # dated when it happened.
    it "still logs one that actually took place" do
      execute(tag: :interview, occurred_at: 1.day.ago, note: "Spoke to Luke for 45 minutes.")

      expect(job.notes.last.tag).to eq("interview")
    end
  end

  # Several roles at one company: a beat must land on the row it is about.
  describe "a company with more than one job on the board" do
    let!(:backend) {
      user.job_applications.create!(company: "ApartmentIQ", role: "Senior Backend Engineer")
    }

    it "picks the row whose role the beat names" do
      execute(role: "Senior Backend Engineer", tag: :acknowledged, note: "Got it.")

      expect(backend.notes.count).to eq(1)
      expect(job.notes.count).to be_zero
    end

    # `role` is the explicit way to say it; the words of the mail are the one
    # that actually turns up, since an ATS receipt quotes the title back.
    it "reads the role out of the mail's own words" do
      execute(note: "Thanks for applying to the Senior Backend Engineer role.", tag: :acknowledged)

      expect(backend.notes.count).to eq(1)
    end

    # Answerable beats silent. A note on the wrong job is permanent; a question
    # naming the roles can simply be answered.
    it "asks which one rather than picking" do
      expect {
        confirm(tag: :heard_back, note: "They wrote back.")
      }.to raise_error(/has 2 applications on the board.*Senior Backend Engineer/m)
    end

    it "asks again rather than guessing when the role names neither" do
      expect {
        confirm(role: "Designer", tag: :heard_back, note: "They wrote.")
      }.to raise_error(/has 2 applications/)
    end
  end

  # Deciding whether a mail really is a rejection means READING it. The sublabel
  # is set with textContent (it holds the sender's words), so a link in it would
  # render as literal markdown; the hint is where the way there goes.
  describe "the mail behind the card" do
    let(:email) {
      user.emails.create!(
        direction: :inbound,
        mail_id:   "pura-1@applytojob.com",
        subject:   "We received your resume",
        blurb:     "Thanks for applying.",
        timestamp: 1.hour.ago.change(usec: 0),
      )
    }

    # Through `confirm`, because the payload a hint really gets is the RESOLVED
    # one and `job_id` only exists there.
    def hint(**payload)
      talent[:hint].call(confirm(**payload)[:resolved], ctx)
    end

    it "offers the email to read before the tap" do
      words = hint(email_id: email.id, tag: :rejected)

      expect(words["tap"]).to include("/emails/#{email.id}")
    end

    # A booking arrives BY MAIL, so a `scheduled` card always takes the mail
    # branch, and it still needs a way through to the application.
    it "offers the row alongside the mail" do
      words = hint(email_id: email.id, tag: :scheduled, follow_up_at: at)

      expect(words["tap"]).to include("/emails/#{email.id}")
      expect(words["tap"]).to include("/interviews/#{job.id}")
      expect(words["tap"]).to include("ApartmentIQ")
    end

    # NEVER NOTHING. The receipt is the only other slot that can carry a link and
    # it does not exist until the row is ticked, so a pending card with no hint
    # has nowhere to go at all.
    it "offers the row when there is no mail to read" do
      words = hint(tag: :heard_back, note: "They wrote.")

      expect(words["tap"]).to include("/interviews/#{job.id}")
      expect(words["tap"]).to include("ApartmentIQ")
    end

    # The receipt already names and links the row once it has run, and saying it
    # twice is the duplication REMOVAL_TALENTS exists to keep off a row.
    it "leaves the ticked row to its receipt when there was no mail" do
      expect(hint(tag: :heard_back, note: "They wrote.")["done"]).to be_nil
    end

    # Confirming IS reading it. The Ardesian row is a COPY, so the real mail is
    # labelled on the Mac off the tap, where a GUI app mid-sync cannot hang a
    # checkbox.
    it "marks it read and archived on confirm, and labels the mail on the Mac" do
      expect(LabelMailWorker).to receive(:perform_async).with(email.id)

      execute(email_id: email.id, tag: :rejected, note: "No thanks.")
      email.reload

      expect(email).to be_read
      expect(email).to be_archived
    end

    it "leaves a mail that was already filed alone" do
      email.update!(read_at: 2.days.ago, archived_at: 2.days.ago)
      expect(LabelMailWorker).not_to receive(:perform_async)

      execute(email_id: email.id, tag: :rejected, note: "No thanks.")
    end

    # Unticking is a correction about the BOARD, so the mail has to come back
    # out of the archive with the note.
    it "puts the mail back when the row is unticked" do
      resolved = confirm(email_id: email.id, tag: :rejected, note: "No thanks.")
      result   = talent[:execute].call(resolved[:resolved], ctx)
      mail_revert = result[:reverts].find { |r| r[:model] == "Email" }

      expect(mail_revert).to be_present
      expect(mail_revert[:before]).to eq({ "read_at" => nil, "archived_at" => nil })
    end

    it "offers no mail revert when there was no email" do
      resolved = confirm(tag: :heard_back, note: "They wrote.")
      result   = talent[:execute].call(resolved[:resolved], ctx)

      expect(result[:reverts].map { |r| r[:model] }).not_to include("Email")
    end
  end

  # On every other tag `follow_up_at` is a chase, stays optional, and goes on
  # the agenda as a task.
  describe "everything that is not a booking" do
    it "wants no time at all" do
      expect { confirm(tag: :heard_back, note: "They wrote back.") }.not_to raise_error
    end

    it "writes an availability chase as a task saying what is owed" do
      execute(tag: :availability, follow_up_at: at, note: "Send times.")
      item = job.notes.last.follow_up_item

      expect(item.kind).to eq("task")
      expect(item.name).to include("ApartmentIQ")
    end
  end

  # The arrival is only filed ahead of this once the mail resolves to a single
  # application, so a company sitting on the board twice reaches this with
  # nothing filed - and an invitation's subject carries the time while its BODY
  # is the only place the link to join appears.
  describe "a mail nothing has filed yet" do
    let(:email) {
      user.emails.create!(
        direction: :inbound,
        mail_id:   "m-11",
        subject:   "Invitation: Phone Interview @ Thu 12pm",
        blurb:     "Phone Interview",
        timestamp: 1.hour.ago.change(usec: 0),
      )
    }
    let(:invite) {
      "Phone Interview\n\nJoin with Google Meet\nhttps://meet.google.com/vhf-auiw-nhq\n\nOrganizer"
    }

    before { allow(Familiar::JobMailOffer).to receive(:mail_text).and_return(invite) }

    it "writes the mail's own words, and carries the link to join onto the calendar row" do
      execute(tag: :scheduled, follow_up_at: at, email_id: email.id,
        note: "Phone interview scheduled for Thu at 12pm.")
      note = job.notes.last

      expect(note.body).to eq(invite)
      expect(note.follow_up_item.notes).to include("https://meet.google.com/vhf-auiw-nhq")
    end

    # Mail we cannot read off disk is a soft failure upstream, and what was
    # said out loud about it is better than an empty beat.
    it "falls back to what was typed when the mail cannot be read" do
      allow(Familiar::JobMailOffer).to receive(:mail_text).and_return(nil)

      execute(tag: :heard_back, email_id: email.id, note: "They wrote back.")

      expect(job.notes.last.body).to eq("They wrote back.")
    end
  end

  # A company on the board several times has its mail filed on the likeliest of
  # those rows, stamped as a guess. `role` is what settles it, and settling it
  # on a sibling MOVES the beat - one mail stays one beat.
  describe "a mail filed on a guessed row" do
    let!(:sibling) { user.job_applications.create!(company: "ApartmentIQ", role: "Backend Engineer") }
    let(:email) {
      user.emails.create!(direction: :inbound, mail_id: "m-12", subject: "Interview availability",
        blurb: "Times?", timestamp: 1.hour.ago.change(usec: 0))
    }
    let!(:guessed) {
      note = job.notes.create!(body: "Times?", tag: :note, occurred_at: email.timestamp,
        source: "Email")
      email.update!(job_triage: email.job_triage.merge(job_note_id: note.id, job_note_guess: true))
      note
    }

    # `role` is how the model names the row, and it is what resolves the call to
    # the sibling in the first place.
    def name_the_sibling
      execute(tag: :availability, email_id: email.id, note: "Times?", role: "Backend Engineer")
    end

    it "moves it rather than filing a second copy, settles the guess, and dispels to the row it was on" do
      result = nil
      expect { result = name_the_sibling }.not_to change(JobNote, :count)

      expect(guessed.reload.job_application_id).to eq(sibling.id)
      expect(guessed.tag).to eq("availability")
      expect(email.reload.job_triage).not_to have_key(:job_note_guess)
      expect(result[:reverts].first[:before]["job_application_id"]).to eq(job.id)
    end

    # Without the stamp an `email_id` beside the wrong `job_id` would drag a
    # settled beat off the application it belongs to.
    it "leaves a filing that was never a guess where it is" do
      email.update!(job_triage: email.job_triage.except(:job_note_guess))

      expect { name_the_sibling }.to change { JobNote.count }.by(1)
      expect(guessed.reload.job_application_id).to eq(job.id)
    end
  end

  # Familiar::JobMailOffer files arriving mail on its row as a plain `note`, so
  # this card is the READING of a row that already exists rather than a new one.
  describe "a mail this row already holds" do
    let(:email) {
      user.emails.create!(
        direction: :inbound,
        mail_id:   "m-9",
        subject:   "Thanks for applying",
        blurb:     "Thanks!",
        timestamp: 1.hour.ago.change(usec: 0),
      )
    }
    let!(:filed) {
      note = job.notes.create!(body: "Thanks!", tag: :note, occurred_at: email.timestamp)
      email.update!(job_triage: email.job_triage.merge(job_note_id: note.id))
      note
    }

    it "revises it rather than filing a second one, keeping the mail's own words", :aggregate_failures do
      filed.update!(source: "Email")

      expect {
        execute(tag: :acknowledged, email_id: email.id, note: "They thanked me for applying")
      }.not_to(change { job.notes.count })

      expect(filed.reload.tag).to eq("acknowledged")
      expect(filed.body).to eq("Thanks!")
    end

    # Unticking must put the tag back, never take the mail off the board.
    it "dispels to the tag it had, not to nothing" do
      result = execute(tag: :rejected, email_id: email.id, note: "No thanks.")
      revert = result[:reverts].first

      expect(revert[:op]).to eq("updated")
      expect(revert[:id]).to eq(filed.id)
      expect(revert[:before]["tag"]).to eq("note")
    end

    # A mail filed against one row must never be dragged onto another by an id.
    it "leaves another application's filed mail alone" do
      other = user.job_applications.create!(company: "Elsewhere")
      email.update!(job_triage: email.job_triage.merge(job_note_id: other.notes.create!(
        body: "Different row.", tag: :note, occurred_at: email.timestamp,
      ).id))

      expect {
        execute(tag: :acknowledged, email_id: email.id, note: "Thanks!")
      }.to change { job.notes.count }.by(1)
    end

    it "still creates when nothing has filed the mail yet" do
      email.update!(job_triage: {})

      expect {
        execute(tag: :acknowledged, email_id: email.id, note: "Thanks!")
      }.to change { job.notes.count }.by(1)
    end

    # JobNote#settle_receipt_after_applied hangs off the note becoming a
    # receipt, which for a filed mail is an UPDATE rather than a create.
    it "still pulls an applied beat back behind the receipt on a retag" do
      applied = job.notes.create!(tag: :applied, occurred_at: email.timestamp + 5.minutes)

      execute(tag: :acknowledged, email_id: email.id, note: "Thanks!")

      expect(applied.reload.occurred_at).to be < email.timestamp
    end
  end
end
