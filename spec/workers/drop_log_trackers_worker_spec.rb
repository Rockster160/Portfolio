RSpec.describe DropLogTrackersWorker, type: :worker do
  def log_at(time, url: "/arcana/invoke/report", ip: "10.0.0.1", user_id: 1)
    LogTracker.create!(
      http_method: "POST",
      url:         url,
      ip_address:  ip,
      user_id:     user_id,
      created_at:  time,
      updated_at:  time,
    )
  end

  it "deletes rows older than the retention window" do
    old = LogTracker.create!(created_at: 6.weeks.ago, updated_at: 6.weeks.ago)
    edge = LogTracker.create!(created_at: (described_class::RETENTION.ago - 1.day), updated_at: 1.day.ago)
    fresh = LogTracker.create!(created_at: 1.day.ago, updated_at: 1.day.ago)

    described_class.new.perform

    expect(LogTracker.exists?(old.id)).to be(false)
    expect(LogTracker.exists?(edge.id)).to be(false)
    expect(LogTracker.exists?(fresh.id)).to be(true)
  end

  it "deletes in batches rather than a single statement" do
    total = (described_class::BATCH_SIZE * 2) + 5
    rows = Array.new(total) { |i|
      { created_at: 6.weeks.ago - i.seconds, updated_at: 6.weeks.ago - i.seconds }
    }
    LogTracker.insert_all(rows) # rubocop:disable Rails/SkipsModelValidations

    expect(LogTracker.connection).to receive(:exec_delete).at_least(:twice).and_call_original

    expect { described_class.new.perform }.to change(LogTracker, :count).by(-total)
  end

  describe "condensing repeated requests" do
    let(:day) { 1.day.ago.utc.beginning_of_day }

    it "keeps only the first of a heartbeat's rows in each hour" do
      first_hour = Array.new(15) { |i| log_at(day + 1.hour + (i * 4).minutes) }
      second_hour = Array.new(15) { |i| log_at(day + 2.hours + (i * 4).minutes) }

      described_class.new.perform

      expect(LogTracker.where(id: first_hour.drop(1) + second_hour.drop(1))).to be_empty
      expect(LogTracker.pluck(:id)).to contain_exactly(first_hour.first.id, second_hour.first.id)
    end

    it "leaves a request seen only a handful of times in a day alone" do
      visits = Array.new(described_class::REPEAT_LIMIT) { |i| log_at(day + 1.hour + i.minutes) }

      described_class.new.perform

      expect(LogTracker.pluck(:id)).to match_array(visits.map(&:id))
    end

    it "counts each caller separately" do
      runaway = Array.new(30) { |i| log_at(day + 1.hour + i.seconds, ip: "10.0.0.1") }
      visitor = Array.new(5) { |i| log_at(day + 1.hour + i.seconds, ip: "10.0.0.2") }
      anonymous = Array.new(5) { |i| log_at(day + 1.hour + i.seconds, user_id: nil) }

      described_class.new.perform

      expect(LogTracker.where(id: runaway.drop(1))).to be_empty
      expect(LogTracker.where(id: visitor + anonymous).count).to eq(10)
    end

    it "leaves the current hour untouched" do
      now = Array.new(30) { |i| log_at(Time.current.utc.beginning_of_hour + i.seconds) }

      described_class.new.perform

      expect(LogTracker.where(id: now).count).to eq(30)
    end

    it "condenses any day it is pointed at, and a second pass finds nothing" do
      old_day = 20.days.ago.utc.beginning_of_day
      burst = Array.new(30) { |i| log_at(old_day + i.minutes) }
      worker = described_class.new

      expect(worker.condense(since: 25.days.ago)).to eq(29)
      expect(LogTracker.where(id: burst.drop(1))).to be_empty
      expect(worker.condense(since: 25.days.ago)).to eq(0)
    end
  end
end
