require "rails_helper"

# Saving a contact and reading an address back off one. Each only ever
# touches the asker's own contacts.
RSpec.describe "Familiar contact talents" do
  let(:user) { create(:user) }
  let(:ctx)  { Familiar::TalentContext.new(user) }

  describe "add_contact" do
    let(:talent) { Familiar::Talents[:add_contact] }

    def confirm(**payload)
      talent[:confirm].call(payload, ctx)
    end

    def add(**payload)
      talent[:execute].call(payload.merge(confirm(**payload)[:resolved]), ctx)
    end

    it "saves a new contact with the address as its primary one" do
      result = add(name: "Whit", address: "1388 E Fort Union Blvd,\nCottonwood Heights")
      contact = user.contacts.find_by(name: "Whit")

      expect(result).to include(created: true, name: "Whit")
      expect(contact.primary_address.street).to eq("1388 E Fort Union Blvd, Cottonwood Heights")
      expect(contact.primary_address.user).to eq(user)
    end

    it "asks before saving, naming what goes in" do
      expect(confirm(name: "Whit", address: "1 Main St", phone: "8015550134")[:summary]).to eq(
        "Add Whit to contacts with 1 Main St · 8015550134?",
      )
    end

    it "keeps the map location when the address geocodes" do
      allow_any_instance_of(AddressBook).to receive(:geocode).and_return([40.62, -111.83])

      add(name: "Whit", address: "1388 E Fort Union Blvd")

      expect(user.contacts.find_by(name: "Whit").primary_address.loc).to eq([40.62, -111.83])
    end

    it "saves the address without a location when it doesn't geocode" do
      add(name: "Whit", address: "Somewhere Unfindable")

      expect(user.contacts.find_by(name: "Whit").primary_address.loc).to eq([nil, nil])
    end

    it "adds the address to a contact that already exists instead of a second one" do
      carlos = user.contacts.create!(name: "Carlos")
      carlos.addresses.create!(user: user, street: "2848 W 7500 S", primary: true)

      result = add(name: "carlos", address: "12 Office Park", label: "work")

      expect(result).to include(created: false, name: "Carlos")
      expect(user.contacts.where(name: "Carlos").count).to eq(1)
      expect(carlos.addresses.ordered.pluck(:street, :label, :primary)).to eq(
        [["2848 W 7500 S", nil, true], ["12 Office Park", "work", false]],
      )
    end

    it "refuses the same address twice" do
      user.contacts.create!(name: "Carlos").addresses.create!(user: user, street: "2848 W 7500 S")

      expect { confirm(name: "Carlos", address: "2848 w 7500 s") }.to raise_error(/already has/)
    end

    it "saves a phone and email with no address" do
      add(name: "Sarah", phone: "801-555-0134", email: "sarah@example.com")

      expect(user.contacts.find_by(name: "Sarah")).to have_attributes(
        phone: "801-555-0134",
        email: "sarah@example.com",
      )
    end

    it "saves a contact with only a note" do
      add(name: "Dana", notes: "vegetarian")

      expect(user.contacts.find_by(name: "Dana").notes).to eq("vegetarian")
    end

    it "names the note when asking" do
      expect(confirm(name: "Dana", phone: "8015550134", notes: "no shellfish")[:summary]).to eq(
        "Add Dana to contacts with 8015550134 · no shellfish?",
      )
    end

    it "adds a note under the ones a contact already has" do
      user.contacts.create!(name: "Carlos", notes: "allergic to peanuts")

      add(name: "carlos", notes: "no shellfish")

      expect(user.contacts.find_by(name: "Carlos").notes).to eq("allergic to peanuts\nno shellfish")
    end

    it "doesn't repeat a note the contact already has" do
      user.contacts.create!(name: "Carlos", notes: "Allergic to peanuts")

      add(name: "Carlos", notes: "allergic to peanuts")

      expect(user.contacts.find_by(name: "Carlos").notes).to eq("Allergic to peanuts")
    end

    it "needs something to save beyond the name" do
      expect { confirm(name: "Whit") }.to raise_error(/nothing to save/)
    end

    it "never touches someone else's contact of the same name" do
      other = create(:user)
      other.contacts.create!(name: "Whit")

      add(name: "Whit", address: "1 Main St")

      expect(other.contacts.find_by(name: "Whit").addresses).to be_empty
      expect(user.contacts.find_by(name: "Whit").primary_address.street).to eq("1 Main St")
    end
  end

  describe "contact_notes" do
    let(:talent) { Familiar::Talents[:contact_notes] }

    def read(**payload)
      talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
    end

    before do
      user.contacts.create!(name: "Carlos", notes: "allergic to peanuts")
      user.contacts.create!(name: "Dana", nickname: "Dee", notes: "vegetarian")
      user.contacts.create!(name: "Whit")
    end

    it "reads the notes for each person named" do
      expect(read(names: "Carlos, Dana and Whit")).to eq(
        people: [
          { name: "Carlos", notes: "allergic to peanuts" },
          { name: "Dana", notes: "vegetarian" },
          { name: "Whit", notes: "nothing saved" },
        ],
      )
    end

    it "says who isn't in their contacts" do
      expect(read(names: "Carlos, Priya")).to eq(
        people:       [{ name: "Carlos", notes: "allergic to peanuts" }],
        not_contacts: ["Priya"],
      )
    end

    it "reads the people named on an event's title and notes" do
      create(:agenda_item, agenda: create(:agenda, user: user), name: "Carlos' birthday party", notes: "Dee is bringing dessert")

      expect(read(event: "birthday party")).to eq(
        event:  "Carlos' birthday party",
        people: [
          { name: "Carlos", notes: "allergic to peanuts" },
          { name: "Dana", notes: "vegetarian" },
        ],
      )
    end

    it "says when an event names nobody in their contacts" do
      create(:agenda_item, agenda: create(:agenda, user: user), name: "Book club")

      expect(read(event: "book club")).to eq(event: "Book club", people: [], event_had_none: true)
    end

    it "never reads someone else's contacts" do
      create(:user).contacts.create!(name: "Priya", notes: "no shellfish")

      expect(read(names: "Priya")).to eq(people: [], not_contacts: ["Priya"])
    end

    it "needs names or an event" do
      expect { read }.to raise_error(/no names or event/)
    end

    it "reads everyone on an event's guest list, with where each one stands" do
      item = create(:agenda_item, agenda: create(:agenda, user: user), kind: :event, name: "Game night", end_at: 2.hours.from_now)
      carlos, whit = user.contacts.where(name: %w[Carlos Whit]).order(:name).to_a
      item.set_guests!([carlos], status: :confirmed)
      item.set_guests!([whit], status: :declined)

      expect(read(event: "game night")).to eq(
        event:  "Game night",
        people: [
          { name: "Carlos", status: "confirmed", notes: "allergic to peanuts" },
          { name: "Whit", status: "declined", notes: "nothing saved" },
        ],
      )
    end

    it "names someone else's contact on a shared event without their notes" do
      partner = create(:user)
      item = create(:agenda_item, agenda: create(:agenda, user: user), kind: :event, name: "Game night", end_at: 2.hours.from_now)
      item.set_guests!([partner.contacts.create!(name: "Mia", notes: "no dairy")], status: :tentative)

      result = read(event: "game night")

      expect(result).to eq(event: "Game night", people: [], other_guests: ["Mia (tentative)"])
      expect(result.to_s).not_to include("dairy")
    end
  end

  describe "edit_agenda_guests" do
    let(:talent) { Familiar::Talents[:edit_agenda_guests] }
    let(:agenda) { create(:agenda, user: user) }
    let!(:item) { create(:agenda_item, agenda: agenda, kind: :event, name: "Game night", start_at: 1.day.from_now, end_at: 1.day.from_now + 2.hours) }

    def confirm(**payload)
      talent[:confirm].call(payload, ctx)
    end

    def edit(**payload)
      talent[:execute].call(payload.merge(confirm(**payload)[:resolved]), ctx)
    end

    before do
      user.contacts.create!(name: "Carlos")
      user.contacts.create!(name: "Dana", nickname: "Dee")
    end

    it "puts contacts on the list as invited when no answer was given" do
      result = edit(item: "game night", names: "Carlos and Dee")

      expect(result).to include(event: "Game night", guests: ["Carlos (invited)", "Dana (invited)"])
    end

    it "marks where someone stands, moving them if they're already on it" do
      edit(item: "game night", names: "Carlos")
      result = edit(item: "game night", names: "Carlos", status: "confirmed")

      expect(result[:guests]).to eq(["Carlos (confirmed)"])
      expect(item.guests.count).to eq(1)
    end

    it "takes someone off the list" do
      edit(item: "game night", names: "Carlos, Dana")
      result = edit(item: "game night", names: "Dana", status: "remove")

      expect(result[:guests]).to eq(["Carlos (invited)"])
    end

    it "lists someone who isn't a contact by name, without saving one" do
      result = edit(item: "game night", names: "Carlos, Priya", status: "confirmed")

      expect(result).to include(guests: ["Carlos (confirmed)", "Priya (confirmed)"])
      expect(user.contacts.where(name: "Priya")).to be_empty
    end

    it "finds someone listed by full name from their first" do
      edit(item: "game night", names: "Priya Shah")

      expect(edit(item: "game night", names: "priya", status: "confirmed")[:guests]).to eq(["Priya Shah (confirmed)"])
      expect(edit(item: "game night", names: "Priya", status: "remove")[:guests]).to eq([])
    end

    it "refuses to take off a name that isn't on the list" do
      expect { confirm(item: "game night", names: "Priya", status: "remove") }.to raise_error(/nobody by that name/)
    end

    it "asks in words that say nobody is told" do
      expect(confirm(item: "game night", names: "Carlos", status: "confirmed")[:summary]).to eq(
        "Mark Carlos confirmed for Game night?",
      )
    end

    it "never puts someone else's contact on the list" do
      create(:user).contacts.create!(name: "Priya")
      edit(item: "game night", names: "Priya")

      expect(item.guests.sole.contact).to be_nil
    end

    it "is put back by a dispel" do
      payload = { item: "game night", names: "Carlos", status: "confirmed" }
      Familiar::Talents.dispatch(talent, payload.merge(confirm(**payload)[:resolved]), ctx)
      expect(item.guests.count).to eq(1)

      Dispel.call(user)

      expect(item.guests.reload).to be_empty
    end
  end

  describe "contact_address" do
    let(:talent) { Familiar::Talents[:contact_address] }

    def look_up(name)
      payload = { name: name }
      talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
    end

    def contact_with(name, addresses)
      user.contacts.create!(name: name).tap { |contact|
        addresses.each { |label, street, primary|
          contact.addresses.create!(user: user, label: label, street: street, primary: primary)
        }
      }
    end

    it "reads a person's primary address" do
      contact_with("Carlos", [[nil, "2848 W 7500 S, West Jordan", true]])

      expect(look_up("Carlos'")).to eq(name: "Carlos", address: { street: "2848 W 7500 S, West Jordan" })
    end

    it "leads with the address the phrase names by label and lists the rest" do
      contact_with("DMV", [["Herriman", "5278 W Anthem Peak Ln", true], ["Riverton", "12830 S Redwood Rd", false]])

      expect(look_up("Riverton DMV")).to eq(
        name:    "DMV",
        address: { street: "12830 S Redwood Rd", label: "Riverton" },
        others:  [{ street: "5278 W Anthem Peak Ln", label: "Herriman" }],
      )
    end

    it "says so when nobody matches" do
      expect { talent[:confirm].call({ name: "Zebulon" }, ctx) }.to raise_error(/no contact matching "Zebulon"/)
    end

    it "says so when the contact has no address" do
      user.contacts.create!(name: "Tim")

      expect { talent[:confirm].call({ name: "Tim" }, ctx) }.to raise_error(/Tim is saved with no address/)
    end

    it "only reads the asker's own contacts" do
      other = create(:user)
      other.contacts.create!(name: "Carlos").addresses.create!(user: other, street: "1 Elsewhere", primary: true)

      expect { talent[:confirm].call({ name: "Carlos" }, ctx) }.to raise_error(/no contact matching/)
    end
  end
end
