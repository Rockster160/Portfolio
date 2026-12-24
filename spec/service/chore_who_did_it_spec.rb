require "rails_helper"

RSpec.describe ChoreWhoDidIt do
  let(:user)      { User.me }
  let(:household) { user.chore_household }
  let!(:partner) {
    create(:user).tap { |u|
      ChoreHouseholdMembership.create!(chore_household: household, user: u)
    }
  }

  def chore!(name, **attrs)
    Chore.create!(
      chore_household: household,
      created_by_user: user,
      name:            name,
      sharing_mode:    :household,
      **attrs,
    )
  end

  def answer!(summons, who)
    summons.update!(response: { "Who did it?" => who.username, "When?" => "" })
    described_class.answer!(user, summons)
  end

  def credited
    ChoreCompletion.where(anonymous: false).where(chore_id: chores.map(&:id))
  end

  describe "the who question" do
    # Made before the partner, so it comes first by id, but joins after them.
    let!(:mom) { create(:user) }

    before {
      ChoreHouseholdMembership.create!(chore_household: household, user: mom)
      user.contacts.create!(name: "Mom", nickname: "Evie, E", friend_id: mom.id)
    }

    def who(person)
      chore = chore!("Dishes", who_did_it: { ask: "household" })
      described_class.ask!(user, chore, at: 5.minutes.ago)
      Summons.where(user: person).last.options.find { |option| option["question"] == "Who did it?" }
    end

    it "puts the person asked first as Me, then everyone in the order they joined" do
      question = who(user)

      expect(question["choices"]).to eq([user.username, partner.username, mom.username])
      expect(question["labels"]).to eq(
        user.username    => "Me",
        partner.username => partner.first_name,
        mom.username     => "Evie",
      )
    end

    it "puts each housemate first on their own copy" do
      question = who(partner)

      expect(question["choices"].first).to eq(partner.username)
      expect(question["labels"]).to include(partner.username => "Me", user.username => user.first_name)
    end
  end

  # The press waits on the rows alone, so a hearth redraws before the form
  # reaches anyone.
  describe "sending the question" do
    let(:chore) { chore!("Dishes", who_did_it: { ask: "household" }) }

    before { allow(Familiar::SummonsDelivery).to receive(:post!) }

    around { |example| Sidekiq::Testing.fake! { example.run } }

    it "marks the chore done and writes each copy before any is sent", :aggregate_failures do
      summons = described_class.ask!(user, chore, at: 5.minutes.ago)

      expect(described_class.waiting?(ChoreCompletion.find(summons.params["completion_id"]))).to be(true)
      expect(Summons.where(user: [user, partner]).count).to eq(2)
      expect(Familiar::SummonsDelivery).not_to have_received(:post!)

      ChoreWhoDidItAskWorker.drain

      expect(Familiar::SummonsDelivery).to have_received(:post!).twice
    end

    it "leaves alone a copy answered before it was sent" do
      summons = described_class.ask!(user, chore, at: 5.minutes.ago)
      answer!(summons, partner)

      ChoreWhoDidItAskWorker.drain

      expect(Familiar::SummonsDelivery).not_to have_received(:post!)
    end
  end

  describe "answering for one item of several under a heading" do
    let!(:heading) { chore!("Refill Item") }
    let!(:food) { chore!("Refill Kitty Food", parent_chore: heading) }
    let!(:litter) { chore!("Fill Kitty Litter", parent_chore: heading, assigned_to_user: partner) }
    let(:chores) { [heading, food, litter] }

    it "credits the item that was done, not its heading" do
      answer!(described_class.ask!(user, food, at: 5.minutes.ago), user)

      expect(credited.sole).to have_attributes(chore_id: food.id, user_id: user.id)
    end

    it "keeps an item assigned to someone when somebody else did it" do
      answer!(described_class.ask!(user, litter, at: 5.minutes.ago), user)

      expect(credited.sole).to have_attributes(chore_id: litter.id, user_id: user.id)
    end

    it "keeps the item when the person named has an item of their own there" do
      answer!(described_class.ask!(user, food, at: 5.minutes.ago), partner)

      expect(credited.sole).to have_attributes(chore_id: food.id, user_id: partner.id)
    end
  end

  describe "answering for one person's half of a split chore" do
    let!(:laundry) { chore!("Laundry") }
    let!(:mine) { chore!("Laundry", parent_chore: laundry, assigned_to_user: user) }
    let!(:theirs) { chore!("Laundry", parent_chore: laundry, assigned_to_user: partner) }
    let(:chores) { [laundry, mine, theirs] }

    it "credits the housemate's own half when they're named" do
      answer!(described_class.ask!(user, mine, at: 5.minutes.ago), partner)

      expect(credited.sole).to have_attributes(chore_id: theirs.id, user_id: partner.id)
    end
  end
end
