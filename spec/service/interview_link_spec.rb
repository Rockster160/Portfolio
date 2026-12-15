require "rails_helper"

RSpec.describe InterviewLink do
  let(:user) { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:application) { user.job_applications.create!(company: "Clio", role: "Senior Software Engineer, Search") }

  def booking(name: "Rocco Nicholls - Acme Screening Interview", notes: nil, metadata: {})
    agenda.agenda_items.create!(
      name:     name,
      kind:     :event,
      start_at: 1.hour.from_now,
      end_at:   2.hours.from_now,
      notes:    notes,
      metadata: metadata,
    )
  end

  def invite_from(address, display: "A Person")
    {
      "invite"    => {
        "uid"         => "uid-1",
        "method"      => "REQUEST",
        "replying_as" => user.email,
      },
      "organizer" => { "email" => address, "display_name" => display },
      "attendees" => [
        { "email" => address, "display_name" => display },
        { "email" => user.email, "self" => true },
      ],
    }
  end

  describe "an invite from the company itself" do
    it "finds the application from the organizer's domain" do
      application
      item = booking(name: "Interview with the team", metadata: invite_from("pat@clio.com"))

      expect(described_class.application_for(item, user)).to eq(application)
    end

    it "stamps the row, so the next read needs none of the matching" do
      application
      item = booking(name: "Interview with the team", metadata: invite_from("pat@clio.com"))
      described_class.application_for(item, user)

      expect(item.reload.job_application_id).to eq(application.id)
    end

    it "leaves locally_modified_at alone, so the stamp is not read as a local edit" do
      application
      item = booking(name: "Interview", metadata: invite_from("pat@clio.com"))
      described_class.application_for(item, user)

      expect(item.reload.locally_modified_at).to be_nil
    end
  end

  describe "the company's name in the title" do
    it "matches when the title names it" do
      application
      item = booking(name: "Rocco Nicholls - Clio Screening Interview")

      expect(described_class.application_for(item, user)).to eq(application)
    end

    it "does not match a title that merely resembles one" do
      application
      item = booking(name: "Call with September")

      expect(described_class.application_for(item, user)).to be_nil
    end
  end

  describe "what it refuses to guess from" do
    it "ignores a scheduler's domain" do
      user.job_applications.create!(company: "Calendly", role: "Engineer")
      item = booking(name: "Interview", metadata: invite_from("notifications@calendly.com"))

      expect(described_class.application_for(item, user)).to be_nil
    end

    it "ignores an ATS domain" do
      user.job_applications.create!(company: "Greenhouse", role: "Engineer")
      item = booking(name: "Interview", metadata: invite_from("no-reply@greenhouse.io"))

      expect(described_class.application_for(item, user)).to be_nil
    end

    it "never resolves to his own address" do
      user.job_applications.create!(company: "Gmail", role: "Engineer")
      item = booking(name: "Interview", metadata: invite_from(user.email))

      expect(described_class.application_for(item, user)).to be_nil
    end

    it "does not cache a miss, so a row opened later still resolves" do
      item = booking(name: "Rocco Nicholls - Clio Screening Interview")
      expect(described_class.application_for(item, user)).to be_nil

      later = application
      expect(described_class.application_for(item.reload, user)).to eq(later)
    end
  end

  describe "the internal row the beat writes" do
    it "still reads the link off the notes" do
      item = booking(name: "Interview", notes: "/interviews/#{application.id}\n\nWhatever else")

      expect(described_class.application_for(item, user)).to eq(application)
    end

    it "prefers a stamp already on the row over anything derived" do
      other = user.job_applications.create!(company: "Podium", role: "Engineer")
      item = booking(
        name:     "Rocco Nicholls - Clio Screening Interview",
        metadata: { "job_application_id" => other.id },
      )

      expect(described_class.application_for(item, user)).to eq(other)
    end
  end

  describe "a row belonging to somebody else" do
    it "does not resolve across users" do
      application
      stranger = create(:user)
      item = booking(name: "Rocco Nicholls - Clio Screening Interview")

      expect(described_class.application_for(item, stranger)).to be_nil
    end
  end

  describe "employer_name" do
    it "reads the label in front of the public suffix" do
      expect(described_class.employer_name("pat.macallister@clio.com")).to eq("clio")
    end

    it "steps past a country-code second level" do
      expect(described_class.employer_name("careers@jobs.acme.co.uk")).to eq("acme")
    end

    it "says nothing for a generic host" do
      expect(described_class.employer_name("someone@gmail.com")).to be_nil
    end
  end
end
