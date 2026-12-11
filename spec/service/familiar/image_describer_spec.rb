require "rails_helper"

RSpec.describe Familiar::ImageDescriber do
  let(:user) { User.me }
  # A real upload rather than a direct-upload placeholder: attaching one runs
  # analysis, which needs the bytes to actually be there.
  let(:blob) {
    ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("not really a jpeg"), filename: "shed.jpg", content_type: "image/jpeg",
    )
  }

  def model_says(text)
    fake = FakeFamiliarClient.new([{ text: text }])
    allow(Familiar::Oracle::Client).to receive(:new).and_return(fake)
    fake
  end

  before { allow(described_class).to receive(:source_url).and_return("https://example.test/shed.jpg") }

  it "writes what the picture is of, its tags, and when it arrived rather than when it was described", :aggregate_failures do
    model_says('{"body": "Two bikes leaning against a shed door.", "tags": ["bike", "shed"]}')
    taken = 3.days.ago.change(usec: 0)

    record = described_class.describe!(user: user, blob: blob, taken_at: taken)

    expect(record.body).to eq("Two bikes leaning against a shed door.")
    expect(record.tag_list).to eq(%w[bike shed])
    expect(record.taken_at).to eq(taken)
  end

  it "survives the model wrapping its JSON in a fence" do
    model_says("```json\n{\"body\": \"A shed.\", \"tags\": [\"shed\"]}\n```")

    expect(described_class.describe!(user: user, blob: blob, taken_at: Time.current).body).to eq("A shed.")
  end

  it "writes nothing rather than a wrong sentence when the reply is unreadable or empty", :aggregate_failures do
    ["I'm not able to help with that.", '{"body": "", "tags": []}'].each do |reply|
      model_says(reply)

      expect(described_class.describe!(user: user, blob: blob, taken_at: Time.current)).to be_nil
    end
    expect(ImageDescription.count).to eq(0)
  end

  # A picture without a description is the situation before any of this
  # existed, and never a reason to fail whatever queued the work.
  it "does not raise when the call fails" do
    allow(Familiar::Oracle::Client).to receive(:new).and_return(FakeFamiliarClient.new([{ error: "rate limited" }]))

    expect { described_class.describe!(user: user, blob: blob, taken_at: Time.current) }.not_to raise_error
    expect(ImageDescription.count).to eq(0)
  end

  # One photo sent in chat and then filed into inventory is one picture in two
  # places. Describing it twice would put two differently worded sentences on
  # the same image and return it twice.
  describe "the same picture turning up again" do
    it "records the new route instead of describing it a second time" do
      model_says('{"body": "A shed.", "tags": []}')
      described_class.describe!(user: user, blob: blob, taken_at: Time.current)
      expect(Familiar::Oracle::Client).not_to receive(:new)

      again = described_class.describe!(user: user, blob: blob, taken_at: Time.current, box_key: "garage")

      expect(ImageDescription.count).to eq(1)
      expect(again.box_key).to eq("garage")
    end

    # The first place it landed is the one the description was written about.
    it "leaves a route that is already there alone" do
      model_says('{"body": "A shed.", "tags": []}')
      described_class.describe!(user: user, blob: blob, taken_at: Time.current, box_key: "garage")

      again = described_class.describe!(user: user, blob: blob, taken_at: Time.current, box_key: "attic")

      expect(again.box_key).to eq("garage")
    end
  end

  describe "what gets queued" do
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

    it "describes a photo the moment it is attached to a message" do
      allow(DescribeImageWorker).to receive(:perform_async)

      MessageIntake.call(
        user: user, conversation: convo, body: "look at this",
        attachment_signed_ids: [blob.signed_id]
      )

      expect(DescribeImageWorker).to have_received(:perform_async).with(user.id, blob.id, hash_including("message_id"))
    end

    it "queues nothing for a message with no pictures on it" do
      allow(DescribeImageWorker).to receive(:perform_async)

      MessageIntake.call(user: user, conversation: convo, body: "just words")

      expect(DescribeImageWorker).not_to have_received(:perform_async)
    end

    it "queues nothing for a picture that already has a sentence on it" do
      model_says('{"body": "A shed.", "tags": []}')
      described_class.describe!(user: user, blob: blob, taken_at: Time.current)
      allow(DescribeImageWorker).to receive(:perform_async)

      DescribeImageWorker.enqueue_for(user: user, blobs: [blob], taken_at: Time.current, box_key: "garage")

      expect(DescribeImageWorker).not_to have_received(:perform_async)
      expect(ImageDescription.first.box_key).to eq("garage")
    end
  end
end
