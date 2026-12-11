require "rails_helper"

# Each spell against its own history: a jump in one window, and a slow climb
# across weeks that no single window shows.
RSpec.describe Arcana::Speed do
  let(:user) { create(:user) }
  let(:spell) { create(:spell, user: user, name: "Garage Check") }
  let(:now)  { Time.zone.parse("2026-12-07 08:00:00") }
  let(:span) { (now - 24.hours)..now }

  # Runs `weeks_back` weeks before the window opens, each taking `ms`. Past the
  # hot table's 30 days they move to the archive under the same id, as they
  # would in production.
  def ran(ms, weeks_back:, count: 4, status: :success)
    count.times do |i|
      started = span.first - (weeks_back - 1).weeks - (i + 1).hours
      run = CastLog.create!(
        user:        user,
        spell:       spell,
        status:      status,
        started_at:  started,
        finished_at: started + (ms / 1000.0).seconds,
      )
      next if started >= now - CastLogArchiveWorker::RETENTION

      CastLogArchive.create!(run.attributes.slice(*CastLogArchiveWorker::COLUMNS))
      run.delete
    end
  end

  def ran_in_window(ms, count: 4)
    count.times do |i|
      started = now - (i + 1).hours
      CastLog.create!(
        user:        user,
        spell:       spell,
        status:      :success,
        started_at:  started,
        finished_at: started + (ms / 1000.0).seconds,
      )
    end
  end

  def speed = described_class.call(user, span)

  it "finds a window whose runs are mostly slower than the weeks before it" do
    (1..4).each { |week| ran(200, weeks_back: week) }
    ran_in_window(900)

    found = speed.spikes.sole
    expect(found).to have_attributes(spell_id: spell.id, name: "Garage Check", kind: :median)
    expect(found.window).to be_within(1).of(900)
    expect(found.usual).to be_within(1).of(200)
  end

  it "finds one run far past the usual worst on an otherwise ordinary day" do
    (1..4).each { |week| ran(200, weeks_back: week) }
    ran_in_window(200, count: 5)
    ran_in_window(30_000, count: 1)

    expect(speed.spikes.sole).to have_attributes(kind: :outlier)
  end

  it "says nothing for a spell that is as slow as it always is" do
    (1..8).each { |week| ran(5_000, weeks_back: week) }
    ran_in_window(5_000)

    expect(speed.spikes).to be_empty
    expect(speed.creeping).to be_empty
  end

  it "leaves a spike unclaimed when there is no history to measure it against" do
    ran(200, weeks_back: 1)
    ran_in_window(5_000)

    expect(speed.spikes).to be_empty
  end

  it "finds a weekly median that has climbed a little every week, archived weeks included" do
    [300, 340, 380, 430, 480, 540, 600, 660].each.with_index { |ms, i| ran(ms, weeks_back: 8 - i) }
    ran_in_window(700)

    found = speed.creeping.sole
    expect(found.kind).to eq(:creep)
    expect(found.weeks.map(&:round)).to eq([300, 340, 380, 430, 480, 540, 600, 660, 700])
    expect(CastLogArchive.where(spell: spell)).to exist
  end

  it "does not call a creep one that went up and came back down" do
    [300, 900, 300, 900, 300, 900, 300, 900].each.with_index { |ms, i| ran(ms, weeks_back: 8 - i) }

    expect(speed.creeping).to be_empty
  end

  it "leaves cancelled runs out, which stop early and read as fast" do
    (1..4).each do |week|
      ran(2_000, weeks_back: week)
      ran(10, weeks_back: week, count: 10, status: :cancelled)
    end
    ran_in_window(2_000)

    expect(speed.spikes).to be_empty
  end
end
