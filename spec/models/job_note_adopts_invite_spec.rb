require "rails_helper"

# ONE ROW FOR ONE INTERVIEW. The beat used to write its own row beside the
# company's invite because the invite could not hold the link to the
# application - its notes are the event description and go back out to the
# attendees. `InterviewLink` put the pointer on `metadata` instead, so the beat
# takes the company's row as its own rather than adding a second one.
RSpec.describe JobNote do
  let(:user) { create(:user) }
  let!(:agenda) { create(:agenda, user: user) }
  let(:application) { user.job_applications.create!(company: "Clio", role: "Senior Engineer") }
  let(:at) { 1.day.from_now.change(min: 15, sec: 0, usec: 0) }

  # The company's own booking, as `Emails::InviteSync` leaves it: keyed on the
  # invite's UID, with no `external_uid` because it never went near Google.
  def mail_invite(name: "Rocco Nicholls - Clio Screening Interview", location: nil)
    agenda.agenda_items.create!(
      name:     name,
      kind:     :event,
      start_at: at,
      end_at:   at + 45.minutes,
      location: location,
      notes:    "Join the Zoom. This interview may be recorded.",
      metadata: { "invite" => { "uid" => "uid-clio-1", "method" => "REQUEST" } },
    )
  end

  def scheduled_beat
    application.notes.create!(
      tag:          :scheduled,
      occurred_at:  Time.current,
      follow_up_at: at,
      body:         "45 minutes with Patrick.",
    )
  end

  describe "when the company already booked that minute" do
    it "takes the invite as its row instead of writing a second one" do
      invite = mail_invite

      expect { scheduled_beat }.not_to(change { agenda.agenda_items.count })
      expect(application.notes.last.agenda_item_id).to eq(invite.id)
    end

    it "stamps the invite, so the prep chain resolves it" do
      invite = mail_invite
      scheduled_beat

      expect(invite.reload.job_application_id).to eq(application.id)
    end

    it "leaves the organizer's own notes alone" do
      invite = mail_invite
      scheduled_beat

      expect(invite.reload.notes).to eq("Join the Zoom. This interview may be recorded.")
    end

    # The hazard the ownership guard exists for: a mail invite has no
    # `external_uid`, so a guard reading only that column called the adopted
    # booking the note's own and the next save with no follow-up time on it
    # would have destroyed the company's booking.
    it "never destroys the invite when the follow-up is cleared" do
      invite = mail_invite
      note = scheduled_beat

      note.update!(follow_up_at: nil)

      expect(AgendaItem.exists?(invite.id)).to be(true)
    end

    it "does not write into the invite when the booking moves" do
      invite = mail_invite
      note = scheduled_beat

      note.update!(follow_up_at: at + 1.hour)

      expect(invite.reload.start_at).to eq(at)
    end
  end

  describe "what it will not adopt" do
    it "writes its own row when the company booked a different minute" do
      mail_invite
      note = application.notes.create!(
        tag:          :scheduled,
        occurred_at:  Time.current,
        follow_up_at: at + 3.hours,
        body:         "A second session.",
      )

      expect(note.agenda_item_id).to be_present
      expect(AgendaItem.find(note.agenda_item_id).metadata["invite"]).to be_nil
    end

    it "writes its own row when the only booking is somebody else's company" do
      mail_invite(name: "Interview with Acme")
      note = scheduled_beat

      expect(AgendaItem.find(note.agenda_item_id).metadata["invite"]).to be_nil
    end

    # A chase task is a different thing to do at a different time, and the
    # interview's invite is not the row for it.
    it "never adopts anything for a chase task" do
      mail_invite
      note = application.notes.create!(
        tag:          :note,
        occurred_at:  Time.current,
        follow_up_at: at,
        body:         "Chase Patrick if nothing lands.",
      )

      expect(AgendaItem.find(note.agenda_item_id).metadata["invite"]).to be_nil
    end
  end

  describe "what the invite gains" do
    it "does not overwrite a location the invite already has" do
      invite = mail_invite(location: "https://zoom.us/j/123")
      scheduled_beat

      expect(invite.reload.location).to eq("https://zoom.us/j/123")
    end
  end
end
