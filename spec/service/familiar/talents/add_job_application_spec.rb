require "rails_helper"

RSpec.describe "add_job_application talent" do
  let(:user) { create(:user) }
  let(:conversation) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let(:ctx) { Familiar::TalentContext.new(user, conversation: conversation) }
  let(:talent) { Familiar::Talents[:add_job_application] }

  def confirm(**payload)
    talent[:confirm].call({ company: "Pellworth Dynamics" }.merge(payload), ctx)
  end

  def execute(**payload)
    talent[:execute].call(confirm(**payload)[:resolved], ctx)
  end

  # Opened on arrival and drawn pre-checked. A row that was never tapped costs
  # the application itself, which is on the board nowhere else; an untick
  # destroys the row and takes its first beat with it.
  it "arrives pre-checked with a way back, and unticking takes the row away" do
    msg = conversation.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok")
    allow(Familiar::Features).to receive_messages(allows_talent?: true, allows_payload?: true)

    action = Familiar::ProposalBuilder.create(
      user: user, message: msg,
      markers: [{ talent_name: :add_job_application, payload: { company: "Pellworth Dynamics", tag: "heard_back" }, span: [0, 0] }],
    )[:action]
    row = action.reload.buttons.first

    expect(row).to include("status" => "executed", "dispellable" => true)
    expect(row.dig("result", "reverts")).to include(include("model" => "JobApplication"))

    Familiar::ProposalExecutor.dispel!(action.id, row["id"])
    expect(user.job_applications.where(company: "Pellworth Dynamics")).to be_empty
  end

  it "creates the row with its first beat, timestamped when the mail came in" do
    arrived = 2.days.ago.change(usec: 0)

    result = execute(
      role: "Staff Engineer", note: "Recruiter reached out.",
      tag: :heard_back, occurred_at: arrived, source: "LinkedIn"
    )

    job = user.job_applications.find_by(company: "Pellworth Dynamics")
    expect(job.role).to eq("Staff Engineer")
    expect(job.notes.count).to eq(1)
    expect(job.notes.first.tag).to eq("heard_back")
    expect(job.notes.first.occurred_at).to be_within(1.second).of(arrived)
    expect(result[:url]).to end_with("/interviews/#{job.id}")
  end

  # A second row for the SAME job splits its timeline, and nothing downstream
  # would ever put them back together. So the beat goes on the row that is there
  # - which is what `execute` has always done when it finds one - rather than
  # being thrown away for arriving a moment late.
  describe "a company that turns out to be on the board already" do
    let!(:row) { user.job_applications.create!(company: "Pellworth Dynamics, Inc.") }

    it "files the beat on it instead of opening a second row" do
      execute(note: "They wrote again.", tag: :heard_back)

      expect(user.job_applications.count).to eq(1)
      expect(row.notes.pluck(:tag)).to eq(["heard_back"])
    end

    it "offers the row to look at when there is no mail" do
      payload = confirm(note: "They wrote again.", tag: :heard_back)[:resolved]

      expect(talent[:hint].call(payload, ctx)["tap"]).to include("/interviews/#{row.id}")
    end

    # Dispel takes back the beat and leaves the row, which was never this card's
    # to remove.
    it "dispels to the row as it was" do
      result = execute(note: "They wrote again.", tag: :heard_back)
      result[:reverts].each { |revert| Familiar::Reverter.call(revert) }

      expect(user.job_applications.count).to eq(1)
      expect(row.notes.count).to be_zero
    end
  end

  # Two rows for one company and no role to pick between them is a coin toss,
  # and a beat on the wrong one is worse than no beat.
  it "refuses when the company is on the board several times and no role says which" do
    user.job_applications.create!(company: "Pellworth Dynamics", role: "Staff Engineer")
    user.job_applications.create!(company: "Pellworth Dynamics", role: "Principal Engineer")

    expect { confirm(note: "They wrote again.") }.to raise_error(/already on the board 2 times/)
  end

  # Three jobs at one place is three rows with three separate outcomes. This is
  # the case the talent exists for, and it was refused outright until now.
  describe "a second role at a company already on the board" do
    let!(:first) {
      user.job_applications.create!(company: "Pellworth Dynamics", role: "Principal Engineer")
    }

    it "opens a row of its own" do
      execute(role: "Staff Frontend Engineer", tag: :applied, note: "Applied.")

      roles = user.job_applications.where(company: "Pellworth Dynamics").pluck(:role)
      expect(roles).to contain_exactly("Principal Engineer", "Staff Frontend Engineer")
    end

    # The same job twice is the thing that must never make a second row. It lands
    # on the one that is there.
    it "never makes a second row for the same job" do
      execute(role: "Principal Engineer", note: "Applied again.", tag: :applied)

      expect(user.job_applications.count).to eq(1)
      expect(first.notes.pluck(:tag)).to eq(["applied"])
    end

    # One row and nothing to tell anything apart: that row is the job, same
    # answer `execute` reaches on its own.
    it "lands on the one row there when this brings no role either" do
      execute(note: "Applied.", tag: :applied)

      expect(user.job_applications.count).to eq(1)
      expect(first.notes.pluck(:tag)).to eq(["applied"])
    end

    # Half the board carries no role at all, so this is the ordinary shape
    # rather than an edge — and with nothing to tell the two apart, a guess
    # would be a duplicate nobody could later separate.
    it "refuses when the row already there has no role recorded" do
      first.update!(role: nil)

      expect { confirm(role: "Staff Frontend Engineer", note: "Applied.") }
        .to raise_error(/no role recorded/)
    end
  end

  # The card is offered against the board as it was, and tapped against the
  # board as it is. JPMorgan and Epicor each got two rows seconds apart when
  # jobhunt wrote the row in between.
  describe "a row that appeared between the offer and the tap" do
    it "lands a role-bearing card on the row for that role" do
      resolved = confirm(role: "Staff Engineer", tag: :acknowledged)[:resolved]
      row      = user.job_applications.create!(company: "Pellworth Dynamics", role: "Staff Engineer")

      result = talent[:execute].call(resolved, ctx)

      expect(result[:joined]).to be(true)
      expect(user.job_applications.count).to eq(1)
      expect(row.notes.pluck(:tag)).to eq(["acknowledged"])
    end

    # Prod 6391: JPMorgan's verification code, offered with no role a minute
    # before jobhunt made row 36.
    it "lands a role-less card on the one row now there" do
      resolved = confirm(note: "A code to confirm who they are.")[:resolved]
      row      = user.job_applications.create!(company: "Pellworth Dynamics", role: "Staff Engineer")

      result = talent[:execute].call(resolved, ctx)

      expect(result[:joined]).to be(true)
      expect(user.job_applications.count).to eq(1)
      expect(row.notes.count).to eq(1)
    end

    it "refuses a role-less card when there are several to choose from" do
      resolved = confirm(note: "A code to confirm who they are.")[:resolved]
      user.job_applications.create!(company: "Pellworth Dynamics", role: "Staff Engineer")
      user.job_applications.create!(company: "Pellworth Dynamics", role: "Principal Engineer")

      expect { talent[:execute].call(resolved, ctx) }.to raise_error(/2 applications on the board now/)
      expect(user.job_applications.count).to eq(2)
    end
  end

  it "refuses an untagged note with nothing in it" do
    expect { confirm(note: "  ") }.to raise_error(/nothing to log/)
  end

  # A tagged beat is a whole fact without a sentence beside it.
  it "takes a tag with no words" do
    execute(tag: :applied, note: "")

    expect(user.job_applications.first.notes.first.tag).to eq("applied")
  end

  it "makes the row alone when there is no beat yet" do
    execute(tag: :note, note: "Saw the listing.")

    expect(user.job_applications.first.notes.count).to eq(1)
  end

  # The note rides on `dependent: :destroy`, so dispel leaves nothing half-made.
  it "dispels to nothing at all" do
    result = execute(note: "Recruiter reached out.", tag: :heard_back)
    revert = result[:reverts].first

    expect(revert).to include(op: "created", model: "JobApplication")
    expect(Familiar::Reverter.reversible?(revert)).to be(true)

    Familiar::Reverter.call(revert)
    expect(user.job_applications.count).to be_zero
    expect(JobNote.count).to be_zero
  end

  it "links the row it made" do
    result = execute(note: "Recruiter reached out.", tag: :heard_back)

    expect(talent[:receipt].call(result, ctx)).to include("[Pellworth Dynamics](")
  end

  # The other half of the job-mail path: mail from a company NOT on the board
  # opens the row here rather than filing a beat, and it is no less an email for
  # that. Same question, same answer as add_job_note.
  describe "the mail behind the card" do
    let(:email) {
      user.emails.create!(
        direction: :inbound,
        mail_id:   "pell-1@greenhouse.test",
        subject:   "Thanks for applying",
        blurb:     "We got it.",
        timestamp: 3.hours.ago.change(usec: 0),
      )
    }

    it "offers the email to read before the tap" do
      words = talent[:hint].call({ company: "Pellworth Dynamics", email_id: email.id }, ctx)

      expect(words["tap"]).to include("/emails/#{email.id}")
    end

    # Landing a beat on a row that already exists is the same question
    # add_job_note's card asks, so it gets the same two links - the mail that
    # decides the tag, and the application it is going onto.
    it "offers the row alongside the mail when there is one" do
      row = user.job_applications.create!(company: "Pellworth Dynamics")
      words = talent[:hint].call(
        { company: "Pellworth Dynamics", email_id: email.id, job_id: row.id }, ctx
      )

      expect(words["tap"]).to include("/emails/#{email.id}")
      expect(words["tap"]).to include("/interviews/#{row.id}")
    end

    # No mail kept, so the LISTING is the only thing there is to look at - and
    # whether a company is worth a row is the question it answers. add_job_note
    # falls back to the board row here; this talent has no row yet, which is the
    # whole point of it.
    it "offers the listing when there is no mail" do
      words = talent[:hint].call(
        { company: "Pellworth Dynamics", url: "https://jobs.lever.co/pellworth/42" }, ctx
      )

      expect(words["tap"]).to include("https://jobs.lever.co/pellworth/42")
    end

    it "says nothing when there is neither" do
      expect(talent[:hint].call({ company: "Pellworth Dynamics" }, ctx)).to be_nil
    end

    # Filing the mail against the beat is what stops the same mail reading as
    # outstanding and being offered again every time the board is looked at.
    it "stamps the beat with the mail's clock and link, files the mail against it, and settles the mail" do
      expect(LabelMailWorker).to receive(:perform_async).with(email.id)

      execute(email_id: email.id, tag: :acknowledged, note: "We got it.")
      note = user.job_applications.find_by(company: "Pellworth Dynamics").notes.first
      email.reload

      expect(note.occurred_at).to eq(email.timestamp)
      expect(note.source).to eq("Email")
      expect(note.url).to include("/emails/#{email.id}")
      expect(email.job_triage[:job_note_id]).to eq(note.id)
      expect(email).to be_read
      expect(email).to be_archived
    end

    it "puts the mail back when the row is unticked" do
      result = execute(email_id: email.id, tag: :acknowledged, note: "We got it.")
      mail_revert = result[:reverts].find { |r| r[:model] == "Email" }

      expect(mail_revert[:before]).to eq({ "read_at" => nil, "archived_at" => nil })
    end
  end
end
