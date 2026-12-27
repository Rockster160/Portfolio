require "rails_helper"

RSpec.describe LocationCache do
  let(:user) { User.me }
  let(:home) { [40.48038, -111.99827] }
  let(:garage) { [40.480456, -111.998311] }
  let(:town) { [40.76379, -111.90071] }
  let(:book) { instance_double(AddressBook, home: instance_double(Address, loc: home)) }

  before do
    allow(User).to receive(:me).and_return(user)
    allow(user).to receive(:address_book).and_return(book)
  end

  describe "at_home?" do
    it "is true for the garage, a few metres off the pin" do
      expect(described_class.at_home?(garage)).to be(true)
    end

    it "is false across town" do
      expect(described_class.at_home?(town)).to be(false)
    end

    # Nothing to compare against is not a reason to answer yes.
    it "is false when the address book has no home in it" do
      allow(book).to receive(:home).and_return(nil)

      expect(described_class.at_home?(garage)).to be(false)
    end

    it "is false with no coordinate" do
      expect(described_class.at_home?(nil)).to be(false)
    end
  end

  # A phone hands over the last fix it had whenever its app starts, however old.
  describe "where they are" do
    it "stays the newest reading when an older one arrives after it" do
      user.crystals.dig_set(:driving, :recent_locations, [{ loc: home, at: 2_000, name: "Home" }])

      described_class.set(town, 1_000)

      expect(described_class.last_coord).to eq(home)
    end
  end
end
