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
