require "rails_helper"

# The board and the mail about it, together. The familiar can only offer to log a beat
# if it can see both the application to hang it on and the message it came in.
RSpec.describe "Familiar job hunt talents" do
  let(:user) { User.me }

  def ctx = Familiar::TalentContext.new(user)

  def run(name, payload)
    talent = Familiar::Talents[name]
    confirm = talent[:confirm].call(payload, ctx)
    [talent[:execute].call(payload.merge(confirm[:resolved] || {}), ctx), confirm]
  end

  def application!(company, status: :active, role: nil)
    JobApplication.create!(
      user: user, company: company, role: role, status: status,
      color: JobApplication::COLORS.first
    )
  end

  def job_mail!(subject:, company:, headline: "They wrote back.", logged: nil, at: 1.day.ago)
    Email.create!(
      user:               user,
      mail_id:            "jh-#{SecureRandom.hex(4)}",
      timestamp:          at,
      direction:          :inbound,
      inbound_mailboxes:  [{ name: nil, address: "rocco@ardesian.com" }],
      outbound_mailboxes: [{ name: "Talent Team", address: "careers@example.com" }],
      subject:            subject,
      blurb:              "Some words.",
      job_triage:         {
        job:         true,
        kind:        "application status",
        company:     company,
        headline:    headline,
        at:          at.iso8601,
        job_note_id: logged,
      }.compact,
    )
  end

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(ActionCable.server).to receive(:broadcast)
    JobApplication.where(user: user).destroy_all
    Email.where(user: user).delete_all
  end

  describe Familiar::JobHunt do
    it "is nothing at all when there is no job search" do
      expect(described_class.context_for(user)).to be_nil
    end

    # A closed application is still something they talk about; `status` is what
    # stops it reading as a live lead.
    it "carries the whole board, what last happened, what is owed, and which mail is filed", :aggregate_failures do
      netflix = application!("Netflix", role: "Senior Engineer")
      netflix.notes.create!(tag: :applied, occurred_at: 3.days.ago, body: "Sent it")
      application!("Visa", status: :rejected)
      application!("Samsara").notes.create!(tag: :recruiter_call, occurred_at: 2.days.ago, follow_up_at: 1.day.from_now)
      job_mail!(subject: "We got it", company: "Netflix")
      job_mail!(subject: "Already filed", company: "Netflix", logged: 99)
      job_mail!(subject: "Website redesign?", company: nil).update!(job_triage: { job: false, kind: "sales outreach" })

      payload = described_class.context_for(user)
      rows = payload[:applications]
      row = rows.find { |a| a[:company] == "Netflix" }
      expect(row).to include(role: "Senior Engineer", notes: 1)
      expect(row[:last_beat]).to be_present
      expect(rows.find { |a| a[:company] == "Visa" }[:status]).to eq("rejected")
      expect(rows.find { |a| a[:company] == "Samsara" }[:follow_up]).to be_present

      mail = payload[:recent_mail]
      expect(mail.pluck(:subject)).to contain_exactly("We got it", "Already filed")
      expect(mail.find { |m| m[:subject] == "We got it" }[:logged]).to be(false)
      expect(mail.find { |m| m[:subject] == "Already filed" }[:logged]).to be(true)
      # One application link by id rather than one url per row.
      expect(payload[:url]).to end_with("/interviews/{id}")
    end

    # The note's own calendar row is the only tie between an application and
    # its interview; the same interview sitting on the calendar by itself is not.
    it "names the calendar rows an application's notes booked, and nothing else", :aggregate_failures do
      agenda = create(:agenda, user: user)
      booked = create(:agenda_item, agenda: agenda, name: "Interview: Samsara", start_at: 2.days.from_now)
      samsara = application!("Samsara")
      note = samsara.notes.create!(tag: :note, occurred_at: 1.day.ago, body: "Booked")
      note.update_column(:agenda_item_id, booked.id)
      application!("Clio").notes.create!(tag: :note, occurred_at: 1.hour.ago, body: "Interview soon")
      create(:agenda_item, agenda: agenda, name: "Clio Screening Interview", start_at: 3.days.from_now)

      rows = described_class.context_for(user)[:applications]
      expect(rows.find { |a| a[:company] == "Samsara" }[:on_calendar]).to contain_exactly(/Interview: Samsara/)
      expect(rows.find { |a| a[:company] == "Clio" }).not_to have_key(:on_calendar)
    end

    it "is reachable through get_context only once the feature is held", :aggregate_failures do
      user.update!(familiar_features: Array(user.familiar_features).map(&:to_s) - ["job_search"])
      expect(Familiar::Features.hidden_sections(user)).to include(:job_search)

      user.update!(familiar_features: Array(user.familiar_features).map(&:to_s) + ["job_search"])
      expect(Familiar::Features.hidden_sections(user)).not_to include(:job_search)
      expect(Familiar::Features.allows_talent?(user, Familiar::Talents[:add_job_note])).to be(true)
    end
  end

  # One person's job hunt: nobody else's companion should know it exists, even
  # if the feature is granted to them.
  describe "who can see any of it" do
    let(:other) {
      User.find_by(id: 4) || create(:user, id: 4, username: "Eve")
    }

    before { other.update!(familiar_features: Familiar::Features::DEFAULT.map(&:to_s)) }

    def grant_other!
      other.update!(familiar_features: Array(other.familiar_features).map(&:to_s) + ["job_search"])
      other.reload
    end

    it "keeps the talent, the section, the page and the board from anyone but the owner, granted or not", :aggregate_failures do
      application!("Netflix")

      expect(Familiar::Features.enabled?(other, :job_search)).to be(false)
      expect(Familiar::Talents.function_schemas(user: other).pluck(:name)).not_to include(:add_job_note)
      expect(Familiar::AppPages.for_user(other).pluck(:name)).not_to include(:interviews)

      grant_other!
      expect(Familiar::Features.enabled?(other, :job_search)).to be(false)
      expect(Familiar::Talents.function_schemas(user: other).pluck(:name)).not_to include(:add_job_note)
      expect(Familiar::Features.hidden_sections(other)).to include(:job_search)
      expect(Familiar::Oracle::ContextTalent.withheld(other)).to include(:job_search)
      nameable = Familiar::Oracle::ContextTalent.schema(user: other).dig(:parameters, :properties, :sections, :items, :enum)
      expect(nameable).not_to include(:job_search)
      expect(Familiar::AppPages.for_user(other).pluck(:name)).not_to include(:interviews)
      # Scoped by user underneath the gate too.
      expect(Familiar::JobHunt.context_for(other)).to be_nil
      expect(Familiar::JobHunt.resolve_application(other, "Netflix")).to be_nil
    end

    it "leaves it working for the owner", :aggregate_failures do
      expect(Familiar::Talents.function_schemas(user: user).pluck(:name)).to include(:add_job_note)
      expect(Familiar::AppPages.for_user(user).pluck(:name)).to include(:interviews)
    end
  end

  describe ".resolve_application with several jobs at one company" do
    let!(:backend) { user.job_applications.create!(company: "Aledade PBC", role: "Senior Backend Engineer") }
    let!(:manager) { user.job_applications.create!(company: "Aledade PBC", role: "Engineering Manager") }

    # Nil is answerable upstream; a guess is silent and permanent.
    it "picks the one whose role the text names, and is nil rather than a guess", :aggregate_failures do
      solo = user.job_applications.create!(company: "Pellworth", role: "Staff Engineer")

      expect(Familiar::JobHunt.resolve_application(user, "Pellworth")).to eq(solo)
      expect(Familiar::JobHunt.resolve_application(user, "Aledade", said: "Senior Backend Engineer")).to eq(backend)
      expect(Familiar::JobHunt.resolve_application(user, "Aledade PBC")).to be_nil
      expect(Familiar::JobHunt.resolve_application(user, "Aledade PBC", said: "Engineer")).to be_nil
      expect(Familiar::JobHunt.applications_for(user, "Aledade PBC")).to contain_exactly(backend, manager)
    end

    # One head word matching two companies is a coin toss; two rows for the
    # SAME company is not.
    it "still refuses a head word that reaches two different companies" do
      user.job_applications.create!(company: "Acme Systems")
      user.job_applications.create!(company: "Acme Robotics")

      expect(Familiar::JobHunt.applications_for(user, "Acme Talent Acquisition")).to be_empty
    end

    describe "at a company where every row carries a long title" do
      let!(:meant) { application!("Oracle", role: "Lead Principal Platform Software Engineer") }
      let!(:other) { application!("Oracle", role: "Sr Lead Software Engineer - Agentic AI Engineer") }

      it "takes the row the text names in full, and stands back when it names neither", :aggregate_failures do
        said = "Application received for Lead Principal Platform Software Engineer We received your application"
        expect(Familiar::JobHunt.resolve_application(user, "Oracle", said: said)).to eq(meant)

        expect(Familiar::JobHunt.resolve_application(user, "Oracle", said: "Application received for Lead Software Engineer")).to be_nil
      end

      it "stands back when the text names two of them whole" do
        application!("Oracle", role: "Lead Principal Platform Software Engineer II")

        expect(Familiar::JobHunt.resolve_application(user, "Oracle", said: "Lead Principal Platform Software Engineer II")).to be_nil
      end
    end
  end

  # Note bodies and links are what the search box wants, and what a resolution
  # must not read.
  describe ".applications_for reads the company and nothing else" do
    let!(:onboard) { user.job_applications.create!(company: "OnBoard", role: "Senior Engineer") }

    it "does not resolve a company off a note or link that mentions it, until the company is on the board", :aggregate_failures do
      onboard.notes.create!(body: "Sourced from the openai jobs page", tag: :note, occurred_at: Time.current)
      onboard.update!(url: "https://jobs.example.com/openai-partner/role/8")

      expect(Familiar::JobHunt.applications_for(user, "OpenAI")).to be_empty
      expect(Familiar::JobHunt.resolve_application(user, "OpenAI")).to be_nil

      real = user.job_applications.create!(company: "OpenAI", role: "Applied AI Engineer, Codex Core Agent")
      expect(Familiar::JobHunt.applications_for(user, "OpenAI")).to eq([real])
      expect(Familiar::JobHunt.resolve_application(user, "OpenAI")).to eq(real)
    end

    it "still catches a misspelled company" do
      user.job_applications.create!(company: "Netflix", role: "Staff Engineer")

      expect(Familiar::JobHunt.applications_for(user, "Netflx").map(&:company)).to eq(["Netflix"])
    end

    it "takes the exact name over a near miss at a different company, and refuses when nothing is exact", :aggregate_failures do
      github = user.job_applications.create!(company: "GitHub")
      gitlab = user.job_applications.create!(company: "GitLab", role: "Staff Backend Engineer (Ruby)")

      expect(Familiar::JobHunt.applications_for(user, "GitHub")).to eq([github])
      expect(Familiar::JobHunt.resolve_application(user, "GitHub")).to eq(github)
      expect(Familiar::JobHunt.applications_for(user, "GitLab")).to eq([gitlab])
      expect(Familiar::JobHunt.applications_for(user, "Gitlob")).to be_empty
    end

    it "leaves the role doing its own job of picking between rows" do
      user.job_applications.create!(company: "Stripe", role: "Staff Backend Engineer")
      picked = user.job_applications.create!(company: "Stripe", role: "Product Designer")

      expect(Familiar::JobHunt.resolve_application(user, "Stripe", said: "Product Designer")).to eq(picked)
    end
  end

  # The legal entity on the paperwork, the brand on the board, and the vendors
  # a process is handed to are all one employer as far as the timeline goes.
  describe "the other names an employer's mail arrives under" do
    let!(:job) {
      application!("iCapital").tap { |row|
        row.update!(known_as: ["Institutional Capital Network", "Accurate", "accurate.com"])
      }
    }

    it "answers to the legal name and the vendor's address, ahead of fuzzy matching", :aggregate_failures do
      other = application!("Accurate Systems")

      expect(Familiar::JobHunt.resolve_application(user, "Institutional Capital Network, Inc.")).to eq(job)
      expect(Familiar::JobHunt.applications_for(user, "Accurate")).to eq([job])
      expect(Familiar::JobHunt.applications_for(user, "Accurate Systems")).to eq([other])
      expect(Familiar::JobHunt.resolve_by_sender(user, ["infoneeded@accurate.com"])).to eq(job)
      expect(Familiar::JobHunt.resolve_by_sender(user, ["recruiter@stripe.com"])).to be_nil
    end

    # Two applications screened by the same vendor say nothing about which one
    # a mail belongs to, and a beat on the wrong one is worse than none.
    it "picks neither when two rows both claim the sender" do
      application!("Wildcat").update!(known_as: ["accurate.com"])

      expect(Familiar::JobHunt.resolve_by_sender(user, ["infoneeded@accurate.com"])).to be_nil
    end
  end

  # Telling one application from another when the mail names a role, at a company
  # with several rows on the board or with no company at all.
  describe ".role_named_in?" do
    let(:job) { application!("Aledade PBC", role: "Principal Engineer - AI Data and Infrastructure") }

    it "matches the row's own role, abbreviated or whole, and nothing thinner", :aggregate_failures do
      [
        ["Application received for Principal Engineer - AI Data and Infrastructure", true],
        ["Application received for Senior Software Engineer I- Fullstack", false],
        # One word shared by nearly every row on the board is not a match.
        ["Update on your Engineer application", false],
        # An ATS headline abbreviates; half the role is enough to be that job.
        ["Application received for Principal Engineer", true],
      ].each do |said, expected|
        expect(Familiar::JobHunt.role_named_in?(job, said)).to be(expected), said
      end
    end

    # The other direction has no company to check against, so it asks for all
    # of it: two thirds of a role is a different role.
    it "asks for the whole role when that is all it has" do
      said = "Application received for Principal Engineer"

      expect(Familiar::JobHunt.role_named_in?(job, said, ratio: Familiar::JobHunt::WHOLE_ROLE)).to be(false)
    end

    # Unanswerable: the caller treats that as "don't refuse".
    it "says no when the row has no role at all" do
      expect(Familiar::JobHunt.role_named_in?(application!("Someone"), "anything")).to be(false)
    end
  end

  describe ".resolve_by_role" do
    before { application!("Fieldwire by Hilti", role: "Senior Backend Engineer") }

    it "finds the row a company-less mail is about, and not a neighbouring role", :aggregate_failures do
      hit = Familiar::JobHunt.resolve_by_role(user, "Application received for Senior Backend Engineer position")
      expect(hit&.company).to eq("Fieldwire by Hilti")

      expect(Familiar::JobHunt.resolve_by_role(user, "Application received for Senior Frontend Engineer")).to be_nil
      expect(Familiar::JobHunt.resolve_by_role(user, "Thank you for your interest in joining our team")).to be_nil
    end

    it "stays out of it when two rows could both be meant" do
      application!("Other Co", role: "Senior Backend Engineer")

      expect(Familiar::JobHunt.resolve_by_role(user, "Application received for Senior Backend Engineer")).to be_nil
    end

    # A word two rows share cannot tell them apart, so a title built only from
    # shared words is refused however exactly it is named, and a role that owns
    # a word of its own is a handle.
    describe "a role with no word of its own" do
      before {
        application!("ApartmentIQ", role: "Senior Software Engineer")
        application!("Symetra", role: "Staff Software Engineer")
        application!("Machinify", role: "Software Architect")
        application!("Shopify", role: "Software Engineer")
        application!("Peregrine Advisors", role: "Generative AI Engineer")
      }

      it "refuses a generic title and takes one that owns a word", :aggregate_failures do
        expect(Familiar::JobHunt.resolve_by_role(user, "Verify candidate account for Software Engineer application")).to be_nil

        hit = Familiar::JobHunt.resolve_by_role(user, "Application received for Generative AI Engineer")
        expect(hit&.company).to eq("Peregrine Advisors")
      end
    end
  end
end
