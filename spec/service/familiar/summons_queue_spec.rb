require "rails_helper"

RSpec.describe Familiar::SummonsQueue do
  let(:user) { User.me }
  let!(:conversation) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
  end

  def ask(title, queue: :check_in)
    user.summonses.create!(
      question: title,
      params:   { queue: queue }.compact,
      options:  [{ type: :text, question: "Notes", default: "" }],
    )
  end

  def posted?(summons)
    Familiar::SummonsDelivery.open_forms(user, summons.id).exists?
  end

  def answer(summons)
    summons.update!(response: { "Notes" => "done" })
    Arcana.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))
  end

  it "asks one at a time, in the order they were made" do
    first  = ask("Period")
    second = ask("Meltdown")

    expect(Familiar::SummonsDelivery.post!(user, first)).to be_present
    expect(Familiar::SummonsDelivery.post!(user, second)).to be_nil
    expect(posted?(second)).to be(false)

    answer(first)

    expect(posted?(second)).to be(true)
    expect(WebPushNotifications).to have_received(:send_to_familiar).twice
  end

  it "asks the next one when the one ahead is skipped" do
    first  = ask("Period")
    second = ask("Meltdown")
    Familiar::SummonsDelivery.post!(user, first)

    first.destroy
    Arcana.invoke(user, :summons, first.with_arcana_attrs(status: :skip))

    expect(posted?(second)).to be(true)
    expect(Familiar::SummonsDelivery.open_forms(user, second.id).count).to eq(1)
  end

  it "never holds a summons from another queue, or one with none" do
    ask("Period")

    expect(described_class.waiting?(ask("Who did it?", queue: :chores))).to be(false)
    expect(described_class.waiting?(ask("Who did it?", queue: nil))).to be(false)
  end

  it "pushes only the one being asked when a spell makes several" do
    ::Arcana.cast(
      user,
      <<~'ARCANA',
        firstData = Hash.new({
          firstQueue = Keyval.new("queue", "check_in")::Keyval
        })::Hash
        first = Summons.create("Period", firstData, {
          firstNotes = SummonsQuestion.text("Notes", "")::SummonsQuestion
        }, true)::Summons
        second = Summons.create("Meltdown", firstData, {
          secondNotes = SummonsQuestion.text("Notes", "")::SummonsQuestion
        }, true)::Summons
      ARCANA
    )

    expect(WebPushNotifications).to have_received(:send_to_familiar).once
  end
end
