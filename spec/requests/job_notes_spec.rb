require "rails_helper"

# Notes on an interview's timeline: the beats he logs, and the pictures pasted
# into them.
RSpec.describe "Interview notes", type: :request do
  let(:user) { create(:user) }
  let(:job) { user.job_applications.create!(company: "Podium") }

  before { sign_in(user) }

  # The two halves of a beat on the page: the version written up from his notes,
  # and the shorthand it was written from. The readable one is what the timeline
  # shows and the one he can edit; the typed one is the record and it stays
  # reachable without a page of its own.
  describe "a beat's two readings" do
    def shorthand
      <<~NOTES.strip
        Round 3 systems design
          1hr, Coder Pad, 2 prong
          Tips:
            1. ASK QUESTIONS, do NOT jump in
            2. MOST SIMPLISITIC DESIGN POSSIBLE
      NOTES
    end

    def note!(**attrs)
      Sidekiq::Testing.fake! {
        job.notes.create!(tag: :recruiter_call, occurred_at: 1.hour.ago, body: shorthand, **attrs)
      }
    end

    it "shows the written-up version with what he typed behind its own arrow" do
      note!(clean_body: "Round 3 is a 1hr systems design interview in Coder Pad.")

      get interview_path(job)

      expect(response.body).to include("Round 3 is a 1hr systems design interview", "As I wrote it")
      expect(response.body).to include("MOST SIMPLISITIC DESIGN POSSIBLE")
    end

    # The press is only drawn where there is something to write up. A rejection
    # mail is already prose, and a button offering to tidy one is a call spent on
    # an ATS receipt.
    it "shows only what he typed when nothing has been written up, offering the press on it but not on mail" do
      note!

      get interview_path(job)

      expect(response.body).to include("MOST SIMPLISITIC DESIGN POSSIBLE", "Write these up")
      expect(response.body).not_to include("As I wrote it")

      job.notes.destroy_all
      job.notes.create!(tag: :rejected, occurred_at: 1.hour.ago, body: shorthand)

      get interview_path(job)
      expect(response.body).not_to include("Write these up")
    end

    it "lets him edit the written-up version without touching what he typed" do
      note = note!(clean_body: "A first pass at it.")

      patch interview_note_path(job, note), params: {
        job_note: { clean_body: "Round 3 is a systems design interview. Ask questions first." },
      }

      expect(note.reload.clean_body).to include("Ask questions first")
      expect(note.body).to eq(shorthand)
    end

    it "takes a press to write them up again" do
      note = note!(clean_body: "A first pass at it.")

      Sidekiq::Testing.fake! {
        expect { post clean_interview_note_path(job, note) }.to change(NoteCleanWorker.jobs, :size).by(1)
      }

      expect(NoteCleanWorker.jobs.last["args"]).to eq([note.id, true])
    end
  end

  # Pictures pasted into a note's body. The upload answers with the markdown that
  # shows the picture, and the timeline renders that markdown as a picture while
  # leaving everything else about the body verbatim.
  #
  # What it REFUSES is the point of the rest: a body is text somebody typed, so
  # an embed is only ever drawn when it points at a picture this app is holding
  # for this user. Anything else stays the characters that were typed, which is
  # what stops a note fetching an image from somewhere else.
  describe "pictures in a note" do
    def picture(name: "IMG (1).PNG", type: "image/png")
      Rack::Test::UploadedFile.new(StringIO.new("fake png"), type, original_filename: name)
    end

    def note!(body)
      Sidekiq::Testing.fake! {
        job.notes.create!(tag: :interview, occurred_at: 1.hour.ago, body: body)
      }
    end

    it "stores the picture, answers with the markdown that shows it, and serves it behind that path" do
      post interview_note_images_path(job), params: { file: picture }

      attachment = job.reload.note_images.sole
      path = interview_note_image_path(attachment.id)
      expect(response.parsed_body["markdown"]).to eq("![Photo](#{path})")

      get path

      expect(response).to redirect_to(rails_blob_path(attachment.blob, only_path: true))
    end

    it "never serves another user's picture" do
      other = create(:user).job_applications.create!(company: "Theirs")
      other.note_images.attach(io: StringIO.new("png"), filename: "theirs.png", content_type: "image/png")
      attachment = other.note_images.sole

      get interview_note_image_path(attachment.id)

      expect(response).not_to redirect_to(rails_blob_path(attachment.blob, only_path: true))
    end

    it "refuses a file that isn't a picture" do
      file = Rack::Test::UploadedFile.new(StringIO.new("%PDF"), "application/pdf", original_filename: "offer.pdf")

      post interview_note_images_path(job), params: { file: file }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(job.reload.note_images.count).to eq(0)
    end

    # A path this app does not serve has nothing to draw, so it reads as what he
    # typed rather than as a broken picture.
    it "draws his own picture in the timeline, links stay clickable, and an embed from elsewhere stays text", :aggregate_failures do
      post interview_note_images_path(job), params: { file: picture }
      path = interview_note_image_path(job.reload.note_images.sole.id)
      note!("Whiteboard they drew the pipeline on\n\n![Photo](#{path})\n\n[the posting](https://podium.test/jobs/1)")
      note!("![Photo](https://tracker.test/pixel.png)")

      get interview_path(job)

      expect(response.body).to include(%(<img src="#{path}" alt="Photo" loading="lazy">))
      expect(response.body).to include("Whiteboard they drew the pipeline on")
      expect(response.body).to include(%(<a href="https://podium.test/jobs/1" target="_blank"))
      expect(response.body).not_to include(%(<img src="https://tracker.test))
      expect(response.body).to include("![Photo](https://tracker.test/pixel.png)")
    end
  end
end
