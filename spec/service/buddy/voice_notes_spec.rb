require "rails_helper"

RSpec.describe Buddy::VoiceNotes do
  let(:user) { User.me }
  let!(:convo) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }
  let(:client) { instance_double(Buddy::GPT::Client) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_byte)
    allow(BuddyVoiceNotesWorker).to receive(:perform_async)
    allow(Buddy::GPT::Fallback).to receive(:reader).and_return(client)
    allow(client).to receive(:stream).and_return(ok: true, text: "- Buy eggs\n- Call the plumber")
  end

  def say(text, session: "notes-1")
    described_class.add!(user: user, conversation: convo, session: session, text: text)
  end

  def notes_in(conversation=convo)
    conversation.byte_messages.where("metadata ->> 'kind' = ?", described_class::KIND)
  end

  it "keeps everything said in one session as one growing message" do
    say("Buy eggs")
    say("  and call   the plumber about the leak ")

    expect(notes_in.count).to eq(1)
    expect(notes_in.first.body).to eq("Buy eggs\n\nand call the plumber about the leak")
    expect(notes_in.first.metadata["hidden"]).to be_nil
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

    expect(BuddyVoiceNotesWorker).to have_received(:perform_async).with(message.id)
    expect(message.reload.metadata["ended_at"]).to be_present

    say("never mind this", session: "notes-2")
    described_class.undo!(user: user, session: "notes-2")
    described_class.finish!(user: user, session: "notes-2")
    expect(BuddyVoiceNotesWorker).to have_received(:perform_async).once
  end

  it "finishes notes a session left open when new ones start in the thread" do
    stale = say("Buy eggs", session: "cut-off")
    say("Call the plumber", session: "next")

    expect(stale.reload.metadata["ended_at"]).to be_present
    expect(BuddyVoiceNotesWorker).to have_received(:perform_async).with(stale.id)
  end

  describe "the summary" do
    it "replies once under the notes with what Claude wrote from the timed transcript" do
      message = say("Buy eggs")
      described_class.finish!(user: user, session: "notes-1")

      2.times { described_class.summarize!(message.reload) }

      expect(Buddy::GPT::Fallback).to have_received(:reader).with(described_class::FALLBACK_MODEL).once
      expect(client).to have_received(:stream).once.with(
        instructions: a_string_including("speech-to-text transcript"),
        input:        [{ role: :user, content: a_string_matching(/\[\d{1,2}:\d\d [AP]M\] Buy eggs/) }],
      )
      reply = convo.byte_messages.inbound.sole
      expect(reply.body).to eq("- Buy eggs\n- Call the plumber")
      expect(reply.metadata).to include("notes_id" => message.id, "source" => "voice_notes")
    end

    it "puts the notes away behind the summary's Raw notes, still whole" do
      message = say("Buy eggs")
      say("call the plumber")
      described_class.summarize!(message.reload)

      expect(message.reload.metadata["hidden"]).to be(true)
      expect(described_class.raw(message).pluck(:text)).to eq(["Buy eggs", "call the plumber"])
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
        expect(convo.byte_messages.inbound.sole.body).to eq("the whole thing")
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
        expect(convo.byte_messages.inbound.sole.body).to eq("done")
      end
    end

    it "raises on a failed call so the job retries, and says so once retries run out" do
      allow(client).to receive(:stream).and_return(ok: false, error: "timed out")
      message = say("Buy eggs")

      expect { described_class.summarize!(message) }.to raise_error(/timed out/)

      described_class.give_up!(message.reload)
      expect(convo.byte_messages.inbound.sole.body).to include("couldn't summarize")
    end
  end

  describe "asked about mid-session" do
    def ask(text, session:)
      ByteMessageIntake.call(
        user:         user,
        conversation: convo,
        body:         text,
        metadata:     { source: "web", voice: session, addressed: true },
      )
    end

    before { allow(BuddyDeliverWorker).to receive(:deliver_after_commit) }

    it "hands a question said in the same session the notes so far, right before it" do
      say("the part number is AB-4471")
      question = ask("what was that part number?", session: "notes-1")

      history = Buddy::GPT::History.build(convo, upto: question)

      expect(history[-2][:content]).to match(/still going.*\n\[\d{1,2}:\d\d [AP]M\] the part number is AB-4471/m)
      expect(history.last[:content].to_s).to include("what was that part number?")
    end

    it "keeps them from a question in any other session" do
      say("the part number is AB-4471")
      question = ask("what was that part number?", session: "elsewhere")

      expect(Buddy::GPT::History.build(convo, upto: question).to_s).not_to include("AB-4471")
    end
  end

  it "replays a line about the notes in Buddy's history, never the transcript" do
    say("the gate code is 4471")
    described_class.finish!(user: user, session: "notes-1")

    history = Buddy::GPT::History.build(convo, upto: nil)

    expect(history.to_s).not_to include("4471")
    expect(history.last[:content]).to match(/\[took notes out loud, .*1 line; your next message summarizes them\]/)
  end
end
