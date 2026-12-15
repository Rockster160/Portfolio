# == Schema Information
#
# Table name: contacts
#
#  id               :bigint           not null, primary key
#  user_id          :bigint
#  name             :text
#  address          :text
#  phone            :text
#  lat              :float
#  lng              :float
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  nickname         :text
#  raw              :jsonb
#  apple_contact_id :text
#  data             :jsonb
#  friend_id        :bigint
#  permit_relay     :boolean          default(TRUE)
#  email            :text
#  notes            :text
#  last_name        :text
#  birth_month      :integer
#  birth_day        :integer
#  birth_year       :integer
#  maiden_name      :text
#

require "rails_helper"

RSpec.describe Contact, type: :model do
  let(:user) { create(:user, phone: 10.times.map { rand(0..9) }.join) }

  describe "birthday (month/day + optional year)" do
    it "has no full_birthdate when the year is unknown" do
      contact = user.contacts.create!(name: "Alex", birth_month: 4, birth_day: 12)

      expect(contact.full_birthdate).to be_nil
      expect(contact.birthday_display).to eq("Apr 12")
    end

    it "builds a full_birthdate once the year is known" do
      contact = user.contacts.create!(name: "Sam", birth_month: 6, birth_day: 1, birth_year: 1985)

      expect(contact.full_birthdate).to eq(Date.new(1985, 6, 1))
      expect(contact.birthday_display).to eq("Jun 1, 1985")
    end

    it "has no display when no birthday is set" do
      contact = user.contacts.create!(name: "Nobody")

      expect(contact.birthday_display).to be_nil
      expect(contact.full_birthdate).to be_nil
    end

    it "persists email, notes and includes the new fields in serialize" do
      contact = user.contacts.create!(
        name:        "Sammy",
        email:       "sam@example.com",
        birth_month: 6,
        birth_day:   1,
        birth_year:  1985,
        maiden_name: "Green",
        notes:       "Owes me $5",
      )
      contact.tags = [Tag.find_or_create_by(name: "friend")]

      serialized = contact.serialize
      expect(serialized[:email]).to eq("sam@example.com")
      expect(serialized[:birth_month]).to eq(6)
      expect(serialized[:birth_day]).to eq(1)
      expect(serialized[:birth_year]).to eq(1985)
      expect(serialized[:maiden_name]).to eq("Green")
      expect(serialized[:notes]).to eq("Owes me $5")
      expect(serialized[:tags]).to eq(["friend"])
    end
  end

  describe "tag_strings" do
    it "creates and assigns tags from a comma-separated string" do
      contact = user.contacts.create!(name: "Jamie")
      contact.tag_strings = "Family, Coworker, Family"

      expect(contact.tags.map(&:name)).to match_array(["family", "coworker"])
      expect(contact.tag_strings).to include("family")
      expect(contact.tag_strings).to include("coworker")
    end

    it "reuses existing tags via find_or_create_by" do
      existing = Tag.create!(name: "family")
      contact = user.contacts.create!(name: "Riley")
      contact.tag_strings = "family"

      expect(contact.tags).to eq([existing])
    end

    it "removes tags dropped from the string" do
      contact = user.contacts.create!(name: "Pat")
      contact.tag_strings = "a, b"
      contact.tag_strings = "b"

      expect(contact.tags.map(&:name)).to eq(["b"])
    end
  end

  describe "#resync" do
    it "pulls email out of raw[:emails] the same way it pulls phone" do
      contact = user.contacts.create!(name: "Placeholder")
      contact.update_columns(
        raw: {
          name:   "Casey",
          phones: [{ value: "+18015551212" }],
          emails: [{ value: "casey@example.com" }],
        },
      )

      contact.resync
      contact.reload

      expect(contact.email).to eq("casey@example.com")
      expect(contact.phone).to eq("8015551212")
    end
  end

  describe ".name_find with comma-separated nicknames" do
    let!(:contact) { user.contacts.create!(name: "Alexander", nickname: "Alex, Al, Xander") }

    it "matches any whole nickname in the list, ignoring case and possessives", :aggregate_failures do
      ["Alex", "Al", "Xander", "xander", "Xander's house"].each do |name|
        expect(user.contacts.name_find(name)).to eq(contact), name
      end
      expect(user.contacts.name_find("Xan")).to be_nil
    end

    it "tolerates missing whitespace around commas" do
      contact.update!(nickname: "Alex,Al,Xander")
      expect(user.contacts.name_find("Al")).to eq(contact)
    end

    it "matches with special-char stripping across tokens" do
      user.contacts.create!(name: "Other", nickname: "OBrien, OB")
      # Query has punctuation → gets stripped; should match "OBrien" token.
      expect(user.contacts.name_find("O'Brien").name).to eq("Other")
    end
  end

  describe "search_terms includes email" do
    it "finds contacts by email substring" do
      user.contacts.create!(name: "Nikki", email: "nikki@example.com")
      user.contacts.create!(name: "Other", email: "someone@else.com")

      results = user.contacts.search("nikki@")
      expect(results.map(&:name)).to eq(["Nikki"])
    end
  end

  describe "deleting" do
    let(:house) { [40.4912477, -112.027592] }

    def add_address(contact, loc)
      Address.create!(user: user, contact: contact, primary: true, street: "5729 Emmeline Dr", loc: loc)
    end

    it "leaves no address behind to name the house after nobody" do
      allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return("Herriman")
      old = user.contacts.create!(name: "Old Lopez")
      add_address(old, [40.4912332, -112.0275863])
      add_address(user.contacts.create!(name: "Lopez"), house)

      old.destroy!

      arrived = [40.49128816, -112.02729747]
      expect(user.address_book.place_name(arrived, establishments: true)).to eq("Lopez")
    end

    it "makes another address primary when the primary one is deleted" do
      contact = user.contacts.create!(name: "Movers")
      first = add_address(contact, house)
      second = Address.create!(user: user, contact: contact, primary: false, street: "1 Other St")

      first.destroy!

      expect(second.reload).to be_primary
    end

    it "can delete a tagged contact" do
      contact = user.contacts.create!(name: "Tagged")
      contact.tag_strings = "family"

      expect { contact.destroy! }.not_to raise_error
      expect(ContactTag.where(contact_id: contact.id)).to be_empty
    end
  end
end
