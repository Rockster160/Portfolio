require "rails_helper"

RSpec.describe "Editing a repeating event" do
  include ActiveSupport::Testing::TimeHelpers

  let(:user)   { create(:user) }
  let(:friend) { create(:user) }
  let(:person) { user }
  let(:agenda) { create(:agenda, user: user) }
  let(:zone)   { ActiveSupport::TimeZone[user.timezone] }
  let(:today)  { zone.today }
  let(:series) {
    create(
      :agenda_schedule, agenda: agenda, kind: :event, name: "Swim", start_time: "17:00",
      duration_minutes: 60, starts_on: today, recurrence: { freq: :daily }
    )
  }

  before {
    travel_to(Time.utc(2027, 1, 5, 18))
    sign_in person
  }

  def occurrence(day) = "p-#{series.id}-#{(today + day).iso8601}"

  def at(day, hour) = (today + day).in_time_zone(zone).change(hour: hour)

  def written(day, **attrs)
    AgendaItem.locate(occurrence(day), agenda: agenda).materialize!(attrs)
  end

  def edit(id, scope:, item:, schedule: nil)
    params = { scope: scope, agenda_item: item, agenda_schedule: schedule }.compact
    patch "/agenda_items/#{id}", params: params, as: :json
  end

  def form(**changes)
    {
      name: "Swim", kind: :event, start_time: "17:00", duration_minutes: 60,
      starts_on: series.starts_on.iso8601, recurrence: { freq: :daily }
    }.merge(changes)
  end

  def names_on(day)
    agenda.reload.visible_items_for(today + day).map(&:name)
  end

  it "keeps deleted dates deleted when the whole series is edited" do
    series.add_excluded_date!(today + 3)

    edit(occurrence(0), scope: :series, item: { name: "Swim team" }, schedule: form(name: "Swim team"))

    expect(response).to be_successful
    expect(series.reload).to have_attributes(name: "Swim team")
    expect(names_on(3)).to eq([])
  end

  it "leaves earlier dates alone when a later one is edited with the ones after it" do
    edit(
      occurrence(4),
      scope: :series, item: { name: "Swim meet", start_at: at(4, 17).to_i },
      schedule: form(name: "Swim meet"),
    )

    expect(response).to be_successful
    expect([1, 3, 4, 9].map { |day| names_on(day) }).to eq(
      [["Swim"], ["Swim"], ["Swim meet"], ["Swim meet"]],
    )
  end

  describe "moving one date and the ones after it" do
    it "keeps the end, deleted dates, address and reminders" do
      series.update!(until_on: today + 20, travel_nav_address: "1 Pool Rd")
      series.add_excluded_date!(today + 8)
      AgendaReminder.create!(user: user, agenda_schedule: series, minutes: [30])

      edit(occurrence(5), scope: :future, item: { start_at: at(5, 18).to_i, end_at: at(5, 19).to_i })

      tail = agenda.agenda_schedules.order(:id).last
      expect(tail).to have_attributes(until_on: today + 20, travel_nav_address: "1 Pool Rd")
      expect(tail.reminders.map(&:minutes)).to eq([["30"]])
      expect(names_on(8)).to eq([])
    end

    it "carries on for the times that are left" do
      series.update!(occurrence_count: 10)

      edit(occurrence(4), scope: :future, item: { start_at: at(4, 18).to_i, end_at: at(4, 19).to_i })

      tail = agenda.agenda_schedules.order(:id).last
      expect(tail).to have_attributes(occurrence_count: 6, until_on: today + 9)
    end

    it "keeps the people asked to a later date" do
      row = written(6)
      AgendaInvitation.create!(agenda_item: row, user: friend, invited_by: user, status: :accepted)

      edit(occurrence(5), scope: :future, item: { start_at: at(5, 18).to_i, end_at: at(5, 19).to_i })

      expect(row.reload.start_at).to eq(at(6, 18))
      expect(row.invitations.map(&:status)).to eq(["accepted"])
      expect(names_on(6)).to eq(["Swim"])
    end
  end

  it "deletes only the moved date, not the regular one on the day it moved to" do
    moved = written(3, start_at: at(4, 12), end_at: at(4, 13), detached_at: Time.current, original_start_at: at(3, 17))

    delete "/agenda_items/#{moved.id}", as: :json

    expect([3, 4].map { |day| names_on(day) }).to eq([[], ["Swim"]])
  end

  it "edits the regular date, not one moved onto the same day" do
    moved = written(3, start_at: at(4, 12), end_at: at(4, 13), detached_at: Time.current, original_start_at: at(3, 17))

    edit(occurrence(4), scope: :occurrence, item: { name: "Swim lesson" })

    expect(moved.reload.name).to eq("Swim")
    expect(names_on(4)).to contain_exactly("Swim", "Swim lesson")
  end

  context "with an editor in another time zone" do
    let(:person) { friend }

    it "takes a new time in the calendar owner's zone" do
      AgendaShare.create!(agenda: agenda, user: friend, permission: :editor)
      friend.update!(timezone: "America/New_York")

      edit(occurrence(0), scope: :series, item: { start_at: at(0, 16).to_i, end_at: at(0, 17).to_i })

      expect(response).to be_successful
      expect(series.reload.start_time.strftime("%H:%M")).to eq("16:00")
    end
  end

  it "says an event that's gone is gone, and has nothing left to delete" do
    patch "/agenda_items/0", params: { agenda_item: { name: "Swim" } }, as: :json
    expect(response).to have_http_status(:not_found)
    delete "/agenda_items/0", as: :json
    expect(response).to have_http_status(:no_content)
  end

  it "tells open pages about dates called off with the series" do
    row = written(6, name: "Swim party", detached_at: Time.current, original_start_at: at(6, 17))
    since = 1.minute.from_now
    travel 2.minutes

    delete "/agenda_items/#{occurrence(5)}", params: { scope: :series }, as: :json
    get "/agenda/sync/delta", params: { since: since.iso8601 }

    changed = response.parsed_body["items"].index_by { |item| item["id"].to_s }
    expect(changed.dig(row.id.to_s, "status")).to eq("cancelled")
  end

  it "doesn't add a date at the end when one is deleted" do
    series.update!(occurrence_count: 5)

    delete "/agenda_items/#{occurrence(2)}", as: :json

    expect(series.reload.until_on).to eq(today + 4)
  end

  it "ends an all-day date at midnight when the clocks change" do
    series.update!(all_day: true, start_time: "00:00", duration_minutes: 1440)

    expect(series.occurrence_end_at(Date.new(2027, 3, 14))).to eq(zone.local(2027, 3, 15))
  end

  it "shows a date that runs for days on each of them" do
    series.update!(starts_on: today, recurrence: { freq: :weekly }, duration_minutes: 3 * 1440, all_day: true, start_time: "00:00")

    expect([0, 2, 3, 9].map { |day| names_on(day) }).to eq([["Swim"], ["Swim"], [], ["Swim"]])
  end

  describe "what an automation runs" do
    let(:runs)   { 'command:"unlock the front door"' }
    let(:person) { friend }

    before {
      AgendaShare.create!(agenda: agenda, user: friend, permission: :editor)
      friend.update!(feature_flags: ["invoke"])
    }

    it "can't be set by an editor through a series or by making one repeat" do
      invocation = form(kind: :invocation, invocation_expression: runs)
      one_off = create(:agenda_item, agenda: agenda, kind: :event, start_at: at(1, 9), end_at: at(1, 10))

      edit(occurrence(0), scope: :series, item: { name: "Swim" }, schedule: invocation)
      expect(response).to have_http_status(:forbidden)
      edit(one_off.id, scope: :series, item: { name: "Swim" }, schedule: invocation)
      expect(response).to have_http_status(:forbidden)
      expect(agenda.agenda_schedules.invocation).to be_empty
    end

    it "can't be rewritten by an editor, who can still rename it" do
      item = create(:agenda_item, agenda: agenda, kind: :invocation, invocation_expression: "lights", start_at: at(1, 9))

      edit(item.id, scope: :occurrence, item: { invocation_expression: runs })
      expect(response).to have_http_status(:forbidden)
      edit(item.id, scope: :occurrence, item: { name: "Lights", kind: :invocation, invocation_expression: "lights" })
      expect(response).to be_successful
      expect(item.reload).to have_attributes(name: "Lights", invocation_expression: "lights")
    end

    it "can't be moved onto someone else's calendar" do
      own = create(:agenda, user: friend)
      item = create(:agenda_item, agenda: own, kind: :invocation, invocation_expression: runs, start_at: at(1, 9))

      edit(item.id, scope: :occurrence, item: { agenda_id: agenda.id })

      expect(response).to have_http_status(:forbidden)
      expect(item.reload.agenda).to eq(own)
    end
  end
end
