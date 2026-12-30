require "rails_helper"

RSpec.describe GlobalSearch do
  let(:user) { create(:user) }
  let(:other) { create(:user) }
  let(:routes) { Rails.application.routes.url_helpers }
  let(:results) { search("zephyr") }

  let!(:records) {
    household = ChoreHousehold.create!(name: "Mine", owner_user: user)
    user.update!(chore_household_id: household.id)
    other_household = ChoreHousehold.create!(name: "Theirs", owner_user: other)
    other.update!(chore_household_id: other_household.id)

    list = create(:list, name: "Zephyr groceries", user: user)
    shared_list = create(:list, name: "Zephyr shared trip", user: other)
    create(:user_list, user: user, list: shared_list, is_owner: false)
    timer_page = create(:timer_page, user: user, name: "Zephyr board", slug: "zephyr-board")
    shared_page = create(:page, user: other, name: "Zephyr shared notes")
    SharedPage.create!(user: user, page: shared_page)

    {
      list:        list,
      shared_list: shared_list,
      items:       Array.new(3) { |i| create(:list_item, list: list, name: "Zephyr milk #{i}") },
      chore:       create(:chore, created_by_user: user, chore_household: household, name: "Zephyr litter"),
      page:        create(:page, user: user, name: "Zephyr notes"),
      shared_page: shared_page,
      timer_page:  timer_page,
      timer:       create(:timer, user: user, name: "Zephyr tea", timer_page: timer_page),
      loose_timer: create(:timer, user: user, name: "Zephyr nap"),
      email:       email_for(user, "Zephyr invoice"),
      stash:       Lore.create!(user: user, kind: :stash, content: "zephyr seed packets"),
      lore:        Lore.create!(user: user, kind: :concept, content: "zephyr is the cat"),
      contact:     user.contacts.create!(name: "Zephyr", last_name: "Jones"),
      box:         create(:box, user: user, name: "Zephyr bin"),
    }
  }

  let!(:others) {
    other_list = create(:list, name: "Zephyr private", user: other)
    other_household = ChoreHousehold.find(other.chore_household_id)

    {
      list:    other_list,
      item:    create(:list_item, list: other_list, name: "Zephyr secret item"),
      chore:   create(:chore, created_by_user: other, chore_household: other_household, name: "Zephyr theirs"),
      page:    create(:page, user: other, name: "Zephyr private page"),
      timer:   create(:timer, user: other, name: "Zephyr their tea"),
      tpage:   create(:timer_page, user: other, name: "Zephyr their board"),
      email:   email_for(other, "Zephyr their invoice"),
      stash:   Lore.create!(user: other, kind: :stash, content: "zephyr their seeds"),
      contact: other.contacts.create!(name: "Zephyr Theirs"),
      box:     create(:box, user: other, name: "Zephyr their bin"),
    }
  }

  before { allow(user).to receive(:me?).and_return(true) }

  def email_for(owner, subject)
    Email.create!(
      user:               owner,
      mail_id:            "gs-#{SecureRandom.hex(4)}",
      timestamp:          1.hour.ago,
      direction:          :inbound,
      inbound_mailboxes:  [{ address: "me@example.com" }],
      outbound_mailboxes: [{ address: "sender@example.com" }],
      subject:            subject,
      blurb:              "",
    )
  end

  def url(path)
    Familiar::AppPages.url_for(path)
  end

  def search(query, limit: GlobalSearch::PER_GROUP)
    described_class.call(user, query, limit: limit)
  end

  def group(results, name)
    results.find { |g| g[:group] == name }&.dig(:results) || []
  end

  it "finds each area's record and links to its own page" do
    expect(group(results, :lists).pluck(:id, :url)).to contain_exactly(
      [records[:list].id, url(routes.list_path(records[:list]))],
      [records[:shared_list].id, url(routes.list_path(records[:shared_list]))],
    )
    expect(group(results, :list_items).pluck(:id)).to match_array(records[:items].map(&:id))
    expect(group(results, :list_items).pluck(:url).uniq).to eq([url(routes.list_path(records[:list]))])
    expect(group(results, :chores).pluck(:id, :url)).to eq(
      [[records[:chore].id, url(routes.chore_routes_edit_path(records[:chore]))]],
    )
    expect(group(results, :pages).pluck(:id)).to contain_exactly(records[:page].id, records[:shared_page].id)
    expect(group(results, :timer_pages).pluck(:id, :url)).to eq(
      [[records[:timer_page].id, url(routes.timer_page_path("zephyr-board"))]],
    )
    expect(group(results, :timers).pluck(:id, :url)).to contain_exactly(
      [records[:timer].id, url(routes.timer_page_path("zephyr-board"))],
      [records[:loose_timer].id, url(routes.timers_path)],
    )
    expect(group(results, :emails).pluck(:id, :url)).to eq(
      [[records[:email].id, url(routes.email_path(records[:email]))]],
    )
    expect(group(results, :stash).pluck(:id)).to eq([records[:stash].id])
    expect(group(results, :lore).pluck(:id)).to eq([records[:lore].id])
    expect(group(results, :contacts).pluck(:id, :url)).to eq(
      [[records[:contact].id, url(routes.edit_contact_path(records[:contact]))]],
    )
    expect(group(results, :boxes).pluck(:id, :url)).to eq(
      [[records[:box].param_key, url("/b/#{records[:box].param_key}")]],
    )
  end

  it "finds a logged event once by name, however often it was logged" do
    2.times { |i| ActionEvent.create!(user: user, name: "Zephyr drops", timestamp: (i + 1).days.ago) }
    ActionEvent.create!(user: other, name: "Zephyr drops", timestamp: 1.hour.ago)

    events = group(search("zephyr"), :events)

    expect(events.pluck(:title)).to eq(["Zephyr drops"])
    expect(events.first[:subtitle]).to start_with("2 logged")
  end

  it "finds events by their notes and logged details, counted by how many mention it" do
    ActionEvent.create!(user: user, name: "Game", notes: "Catan", data: { players: { "Zephyr" => 9 } })
    ActionEvent.create!(user: user, name: "Game", notes: "Zephyr Quest", data: { players: { "Al" => 3 } })
    ActionEvent.create!(user: user, name: "Game", notes: "Yro", data: { players: { "Al" => 4 } })

    events = group(search("zephyr"), :events)

    expect(events.pluck(:title)).to eq(["Game"])
    expect(events.first[:subtitle]).to start_with("2 logged")
  end

  it "finds a contact by what's kept on them, never another person's" do
    mine = user.contacts.create!(name: "Ada", notes: "met at the quarry", phone: "555-0101")
    other.contacts.create!(name: "Bo", notes: "quarry neighbour")

    expect(group(search("quarry"), :contacts).pluck(:id)).to eq([mine.id])
    expect(group(search("555-0101"), :contacts).pluck(:id)).to eq([mine.id])
  end

  it "finds a calendar item by name or notes, nearest first, opening on its day" do
    agenda = Agenda.create!(user: user, name: "Mine")
    item = ->(name, at, notes: nil) {
      AgendaItem.create!(
        agenda:   agenda,
        name:     name,
        notes:    notes,
        kind:     :event,
        status:   :confirmed,
        start_at: at,
        end_at:   at + 30.minutes,
      )
    }
    later = item.call("Quarry tour", 40.days.from_now)
    sooner = item.call("Quarry tour", 3.days.from_now)
    before = item.call("Quarry tour", 5.days.ago)
    noted = item.call("Hike", 2.days.from_now, notes: "bring the lapis map")

    hits = group(search("quarry tour"), :agenda)
    expect(hits.pluck(:id)).to eq([sooner.id, later.id, before.id])
    day = sooner.start_at.in_time_zone(user.timezone).to_date.iso8601
    expect(hits.first[:url]).to eq(url(routes.day_path(date: day)))
    expect(group(search("lapis"), :agenda).pluck(:id)).to eq([noted.id])
  end

  it "finds a recipe by what goes in it, never another person's private one" do
    mine = Recipe.create!(user: user, title: "Weeknight Soup", ingredients: "2 cups farro\n1 onion")
    Recipe.create!(user: other, title: "Their Salad", ingredients: "farro", public: false)

    hits = group(search("farro"), :recipes)
    expect(hits.pluck(:id, :url)).to eq([[mine.id, url(routes.recipe_path(mine))]])
  end

  it "finds the household's games by who played, newest first, saying who won" do
    play = ->(name, players, winners, at, owner: user, status: :finished) {
      owner.game_plays.create!(
        name:         name,
        client_uuid:  SecureRandom.uuid,
        status:       status,
        started_at:   at,
        players:      players.map { |player| { "name" => player } },
        winner_names: winners,
      )
    }
    older = play.call("Catan", %w[Whit Rocco], ["Rocco"], 20.days.ago)
    newer = play.call("Yro", %w[Whit Alex], ["Whit"], 2.days.ago)
    play.call("Catan", %w[Whit Rocco], [], 1.hour.ago, status: :active)
    play.call("Catan", %w[Whit], ["Whit"], 1.day.ago, owner: other)

    hits = group(search("whit"), :games)
    expect(hits.pluck(:id)).to eq([newer.id, older.id])
    expect(hits.first[:subtitle]).to end_with("won by Whit")
    expect(hits.first[:url]).to eq(url(routes.game_play_path(newer.id)))
  end

  it "leaves out the groups a caller asks to skip" do
    user.game_plays.create!(name: "Zephyr Run", client_uuid: SecureRandom.uuid, status: :finished)

    expect(described_class.call(user, "zephyr", skip: [:games, :lists]).pluck(:group)).not_to include(:games, :lists)
    expect(search("zephyr").pluck(:group)).to include(:games, :lists)
  end

  it "uses symbols for groups and icons" do
    hits = results.flat_map { |g| g[:results] }
    expect(results.pluck(:group)).to all(be_a(Symbol))
    expect(hits.pluck(:icon)).to all(be_a(Symbol))
  end

  it "never returns another user's private records" do
    hits = results.flat_map { |g| g[:results] }
    found = hits.map { |hit| [hit[:group], hit[:id]] }

    expect(found).not_to include(
      [:lists, others[:list].id],
      [:list_items, others[:item].id],
      [:chores, others[:chore].id],
      [:pages, others[:page].id],
      [:timers, others[:timer].id],
      [:timer_pages, others[:tpage].id],
      [:emails, others[:email].id],
      [:stash, others[:stash].id],
      [:contacts, others[:contact].id],
      [:boxes, others[:box].param_key],
    )
  end

  it "leaves lore out for anyone without the page that shows them" do
    allow(user).to receive(:me?).and_return(false)

    expect(group(results, :stash)).to be_empty
    expect(group(results, :lore)).to be_empty
  end

  it "returns nothing for a blank query" do
    expect(search("")).to eq([])
    expect(search("   ")).to eq([])
    expect(search(nil)).to eq([])
    expect(described_class.call(nil, "zephyr")).to eq([])
  end

  it "holds the per-group limit" do
    limited = search("zephyr", limit: 2)

    expect(limited.map { |g| g[:results].length }).to all(be <= 2)
    expect(group(limited, :list_items).length).to eq(2)
  end

  it "ranks the closest name first" do
    exact = create(:list, name: "Zephyr", user: user)

    expect(group(search("zephyr"), :lists).first[:id]).to eq(exact.id)
  end

  it "treats LIKE wildcards as plain text" do
    expect(search("%")).to eq([])
  end
end
