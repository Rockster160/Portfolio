require "rails_helper"

RSpec.describe Familiar::VoiceNotes do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:client) { instance_double(Familiar::Oracle::Client) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(FamiliarVoiceNotesWorker).to receive(:perform_async)
    allow(FamiliarInterviewTipWorker).to receive(:perform_async)
    allow(Familiar::Oracle::Fallback).to receive(:reader).and_return(client)
    allow(client).to receive(:stream).and_return(ok: true, text: "- Buy eggs\n- Call the plumber")
  end

  # `speaker` puts the whole pause down to one voice; `runs` splits it.
  def say(text, session: "notes-1", speaker: nil, runs: nil, style: nil, **extra)
    runs ||= [{ speaker: speaker, text: text }] if speaker
    described_class.add!(
      user:         user,
      conversation: convo,
      session:      session,
      text:         text,
      runs:         runs,
      style:        style,
      **extra,
    )
  end

  def notes_in(conversation=convo)
    conversation.messages.where("metadata ->> 'kind' = ?", described_class::KIND)
  end

  it "keeps everything said in one session as one growing message" do
    say("Buy eggs")
    say("  and call   the plumber about the leak ")

    expect(notes_in.count).to eq(1)
    expect(notes_in.first.body).to eq("Buy eggs\n\nand call the plumber about the leak")
    expect(notes_in.first.metadata["hidden"]).to be_nil
  end

  it "keeps a line taken back, marked, out of the notes but in Raw notes" do
    say("Buy eggs")
    message = say("buy milk")
    described_class.undo!(user: user, session: "notes-1")
    described_class.summarize!(message.reload)

    expect(client).to have_received(:stream).with(
      instructions: anything,
      input:        [{ role: :user, content: satisfy { |text| text.exclude?("buy milk") } }],
    )
    expect(described_class::Lines.raw(message).map { |line| line.slice(:text, :removed) }).to eq(
      [{ text: "Buy eggs", removed: false }, { text: "buy milk", removed: true }],
    )
  end

  it "keeps a line that arrives after the notes ended, and one sent twice only once" do
    message = say("Buy eggs", id: "line-1", at: 10.minutes.ago.iso8601)
    described_class.finish!(user: user, session: "notes-1")
    described_class.summarize!(message.reload)

    late = 5.minutes.ago.change(usec: 0)
    say("and call the plumber", id: "line-2", at: late.iso8601)
    say("and call the plumber", id: "line-2", at: late.iso8601)

    expect(notes_in.count).to eq(1)
    expect(described_class::Lines.raw(message.reload).pluck(:text)).to eq(["Buy eggs", "and call the plumber"])
    expect(Time.zone.parse(message.metadata["lines"].last["at"])).to eq(late)
    expect(message.metadata["hidden"]).to be(true)
  end

  it "replaces a line saved while it was still being said with its later words" do
    started = 2.minutes.ago.change(usec: 0)
    message = say("Tell me about", id: "line-1", at: started.iso8601, partial: true, speaker: 1)
    say("Tell me about the job runner you built", id: "line-1", at: Time.current.iso8601)
    say("Next question", id: "line-2")

    line = message.reload.metadata["lines"].first
    expect(described_class::Lines.raw(message).pluck(:text)).to eq(
      ["Tell me about the job runner you built", "Next question"],
    )
    expect(line).not_to have_key("runs")
    expect(Time.zone.parse(line["at"])).to eq(started)
  end

  it "puts a line read off the recording afterwards where it was said" do
    say("Welcome in", id: "line-1", at: 10.minutes.ago.iso8601)
    say("Any questions for us?", id: "line-2", at: 2.minutes.ago.iso8601)
    message = say("So tell me about yourself", id: "audio-1", at: 6.minutes.ago.iso8601)

    expect(described_class::Lines.raw(message).pluck(:text)).to eq(
      ["Welcome in", "So tell me about yourself", "Any questions for us?"],
    )
  end

  it "never brings back a line taken back when its words arrive again" do
    say("buy milk", id: "line-1", partial: true)
    described_class.undo!(user: user, session: "notes-1")
    message = say("buy milk and bread", id: "line-1")

    expect(described_class::Lines.raw(message).map { |line| line.slice(:text, :removed) }).to eq(
      [{ text: "buy milk", removed: true }],
    )
  end

  it "takes back the last line, and hides notes with nothing left" do
    say("Buy eggs")
    say("buy milk")

    expect(described_class.undo!(user: user, session: "notes-1")).to eq("buy milk")
    expect(notes_in.first.body).to eq("Buy eggs")

    described_class.undo!(user: user, session: "notes-1")
    expect(notes_in.first.metadata["hidden"]).to be(true)
  end

  it "queues the summary when the session ends, and not for empty notes" do
    message = say("Buy eggs")
    described_class.finish!(user: user, session: "notes-1")

    expect(FamiliarVoiceNotesWorker).to have_received(:perform_async).with(message.id)
    expect(message.reload.metadata["ended_at"]).to be_present

    say("never mind this", session: "notes-2")
    described_class.undo!(user: user, session: "notes-2")
    described_class.finish!(user: user, session: "notes-2")
    expect(FamiliarVoiceNotesWorker).to have_received(:perform_async).once
  end

  it "finishes notes a session left open when new ones start in the thread" do
    stale = say("Buy eggs", session: "cut-off")
    say("Call the plumber", session: "next")

    expect(stale.reload.metadata["ended_at"]).to be_present
    expect(FamiliarVoiceNotesWorker).to have_received(:perform_async).with(stale.id)
  end

  describe "the summary" do
    it "replies once under the notes with what Claude wrote from the timed transcript" do
      message = say("Buy eggs")
      described_class.finish!(user: user, session: "notes-1")

      2.times { described_class.summarize!(message.reload) }

      expect(Familiar::Oracle::Fallback).to have_received(:reader).with(described_class::FALLBACK_MODEL).once
      expect(client).to have_received(:stream).once.with(
        instructions: a_string_including("speech-to-text transcript"),
        input:        [{ role: :user, content: a_string_matching(/\[\d{1,2}:\d\d [AP]M\] Buy eggs/) }],
      )
      reply = convo.messages.inbound.sole
      expect(reply.body).to eq("- Buy eggs\n- Call the plumber")
      expect(reply.metadata).to include("notes_id" => message.id, "source" => "voice_notes")
    end

    it "puts the notes away behind the summary's Raw notes, still whole" do
      message = say("Buy eggs")
      say("call the plumber")
      described_class.summarize!(message.reload)

      expect(message.reload.metadata["hidden"]).to be(true)
      expect(described_class::Lines.raw(message).pluck(:text)).to eq(["Buy eggs", "call the plumber"])
    end

    describe "notes too long for one pass" do
      before { stub_const("#{described_class}::BATCH_CHARS", 100) }

      def long_notes
        message = nil
        6.times { |i| message = say("note number #{i} about the garden shed") }
        message.reload
      end

      it "works each batch into one running summary, and replies with the last" do
        drafts = ["draft one", "draft two", "the whole thing"]
        allow(client).to receive(:stream) { { ok: true, text: drafts.shift } }

        described_class.summarize!(long_notes)

        expect(client).to have_received(:stream).exactly(3).times
        expect(client).to have_received(:stream).with(
          instructions: a_string_including("a part at a time"),
          input:        [{ role: :user, content: a_string_matching(/draft one.*next part.*note number 2/m) }],
        )
        expect(client).to have_received(:stream).with(
          instructions: a_string_including("a part at a time"),
          input:        [{ role: :user, content: a_string_matching(/draft two.*note number 4.*note number 5/m) }],
        )
        expect(convo.messages.inbound.sole.body).to eq("the whole thing")
      end

      it "carries on from the last batch it finished when a retry comes" do
        answers = [{ ok: true, text: "draft one" }, { ok: false, error: "timed out" }]
        allow(client).to receive(:stream) { answers.shift || { ok: true, text: "draft three" } }
        message = long_notes

        expect { described_class.summarize!(message) }.to raise_error(/timed out/)
        allow(client).to receive(:stream).and_return({ ok: true, text: "draft two" }, { ok: true, text: "done" })
        described_class.summarize!(message.reload)

        expect(client).to have_received(:stream).with(
          instructions: anything,
          input:        [{ role: :user, content: a_string_starting_with("My notes:") }],
        ).once
        expect(convo.messages.inbound.sole.body).to eq("done")
      end
    end

    it "raises on a failed call so the job retries, and says so once retries run out" do
      allow(client).to receive(:stream).and_return(ok: false, error: "timed out")
      message = say("Buy eggs")

      expect { described_class.summarize!(message) }.to raise_error(/timed out/)

      described_class.give_up!(message.reload)
      expect(convo.messages.inbound.sole.body).to include("couldn't summarize")
    end
  end

  describe "asked about mid-session" do
    def ask(text, session:)
      MessageIntake.call(
        user:         user,
        conversation: convo,
        body:         text,
        metadata:     { source: "web", voice: session, addressed: true },
      )
    end

    before { allow(FamiliarDeliverWorker).to receive(:deliver_after_commit) }

    it "hands a question said in the same session the notes so far, right before it" do
      say("the part number is AB-4471")
      question = ask("what was that part number?", session: "notes-1")

      history = Familiar::Oracle::History.build(convo, upto: question)

      expect(history[-2][:content]).to match(/still going.*\n\[\d{1,2}:\d\d [AP]M\] the part number is AB-4471/m)
      expect(history.last[:content].to_s).to include("what was that part number?")
    end

    it "keeps them from a question in any other session" do
      say("the part number is AB-4471")
      question = ask("what was that part number?", session: "elsewhere")

      expect(Familiar::Oracle::History.build(convo, upto: question).to_s).not_to include("AB-4471")
    end
  end

  describe "a meeting" do
    def meeting
      say("Morning all", speaker: 1, style: :meeting)
      say(
        "the export ships Friday. Friday works, I'll tell support",
        runs: [
          { speaker: 1, text: "the export ships Friday." },
          { speaker: 2, text: "Friday works, I'll tell support" },
        ],
      )
      say("thanks")
    end

    it "shows the back and forth, one turn per speaker" do
      message = meeting

      expect(message.reload.body).to eq(
        <<~TXT.strip,
          **Speaker 1:** Morning all the export ships Friday.

          **Speaker 2:** Friday works, I'll tell support

          thanks
        TXT
      )
    end

    it "keeps each pause as heard, with who said what beside it" do
      raw = described_class::Lines.raw(meeting)

      expect(raw.pluck(:text)).to eq(
        ["Morning all", "the export ships Friday. Friday works, I'll tell support", "thanks"],
      )
      expect(raw.second[:runs]).to eq(
        [
          { speaker: "Speaker 1", text: "the export ships Friday." },
          { speaker: "Speaker 2", text: "Friday works, I'll tell support" },
        ],
      )
      expect(raw.third[:runs]).to be_nil
    end

    it "is written up as a meeting, from the transcript with who said what" do
      message = meeting
      described_class.finish!(user: user, session: "notes-1")
      described_class.summarize!(message.reload)

      expect(client).to have_received(:stream).with(
        instructions: a_string_including("A meeting was recorded"),
        input:        [{ role: :user, content: a_string_matching(/\] Speaker 2: Friday works/) }],
      )
      expect(described_class.standin(message.reload)).to start_with("[recorded a meeting, ")
    end

    it "keeps the style it started with" do
      say("one", style: :meeting)
      message = say("two", style: :interview)

      expect(described_class.style_of(message)).to eq(:meeting)
    end
  end

  describe "an interview" do
    let(:job) { JobApplication.create!(user: user, company: "Acme", role: "Backend engineer") }

    def interview
      say("Tell me about a system you scaled", speaker: 1, style: :interview)
    end

    it "looks for a tip after each line" do
      message = interview
      say("Sure, the job runner", speaker: 2)

      expect(FamiliarInterviewTipWorker).to have_received(:perform_async).with(message.id, 1)
      expect(FamiliarInterviewTipWorker).to have_received(:perform_async).with(message.id, 2)
    end

    it "looks again once a line saved mid-sentence is finished, not at every save of it" do
      message = say("Tell me about", id: "line-1", partial: true, speaker: 1, style: :interview)
      say("Tell me about a system", id: "line-1", partial: true, speaker: 1)
      say("Tell me about a system you scaled", id: "line-1", speaker: 1)

      expect(FamiliarInterviewTipWorker).to have_received(:perform_async).with(message.id, 1).twice
    end

    it "posts a tip quietly, knowing the interview and what it already said" do
      InterviewPrep.create!(job_application: job, interview_at: 10.minutes.from_now, body: "Acme runs Kafka.")
      message = interview
      allow(client).to receive(:stream).and_return(ok: true, text: "- Lead with the job runner")

      Familiar::InterviewTips.tip!(message, 1)
      say("and how did you measure it?", speaker: 1)
      Familiar::InterviewTips.tip!(message.reload, 2)

      tips = convo.messages.inbound.where("metadata ->> 'source' = ?", Familiar::InterviewTips::SOURCE)
      expect(tips.count).to eq(2)
      expect(tips.first.metadata["in_reply_to"]).to eq(message.id)
      expect(WebPushNotifications).not_to have_received(:send_to_familiar)
      expect(client).to have_received(:stream).with(
        instructions: a_string_including("listening in on a job interview"),
        input:        [{
          role:    :user,
          content: a_string_matching(/Company: Acme.*Acme runs Kafka.*Tips you already gave.*Lead with/m),
        }],
      )
    end

    it "says nothing when nothing calls for a tip" do
      allow(client).to receive(:stream).and_return(ok: true, text: "NONE")

      Familiar::InterviewTips.tip!(interview, 1)

      expect(convo.messages.inbound.count).to eq(0)
    end

    it "leaves a line to the newer one's look, and a running look to itself" do
      message = interview
      say("Sure", speaker: 2)

      expect(Familiar::InterviewTips.tip!(message.reload, 1)).to be_nil

      message.update!(metadata: message.metadata.merge("tipping_at" => Time.current.iso8601))
      expect(Familiar::InterviewTips.tip!(message, 2)).to be_nil
      expect(client).not_to have_received(:stream)
    end

    it "is written up for them with what it was for" do
      JobNote.create!(job_application: job, tag: :scheduled, follow_up_at: 5.minutes.from_now, occurred_at: 2.days.ago)
      message = interview
      described_class.summarize!(message.reload)

      expect(client).to have_received(:stream).with(
        instructions: a_string_including("A job interview was recorded"),
        input:        [{ role: :user, content: a_string_matching(/Role: Backend engineer.*My notes:/m) }],
      )
    end
  end

  it "replays a line about the notes in Familiar's history, never the transcript" do
    say("the gate code is 4471")
    described_class.finish!(user: user, session: "notes-1")

    history = Familiar::Oracle::History.build(convo, upto: nil)

    expect(history.to_s).not_to include("4471")
    expect(history.last[:content]).to match(/\[took notes out loud, .*1 line; your next message summarizes them\]/)
  end
end
