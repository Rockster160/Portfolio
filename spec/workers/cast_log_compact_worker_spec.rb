RSpec.describe CastLogCompactWorker, type: :worker do
  let(:user) { FactoryBot.create(:user, phone: "5559990001") }
  let(:spell) { Spell.create!(user: user, name: "Compact Subject", attunement: "incant:cmp", code: "// noop", enabled: true) }

  def make_cast_log(spell:, status:, started_at:, with_payload: true)
    payload = with_payload ? CastLogPayload.create!(code: "x", input_data: {}, ctx: {}) : nil
    CastLog.create!(
      user: user, spell: spell, status: status, auth_type: :invoke,
      started_at: started_at, finished_at: started_at + 0.1.seconds,
      payload: payload
    )
  end

  it "leaves the most recent N per (user, spell, status) intact" do
    n = CastLogCompactWorker::RETENTION_PER_GROUP
    base = 1.hour.ago
    (n + 5).times { |i| make_cast_log(spell: spell, status: :success, started_at: base + i.seconds) }

    expect { described_class.new.perform }.to change(CastLogPayload, :count).by(-5)

    kept = spell.cast_logs.success.order(started_at: :desc).limit(n)
    expect(kept.all? { |e| e.payload_id.present? }).to be(true)

    older = spell.cast_logs.success.order(started_at: :desc).offset(n)
    expect(older.all? { |e| e.payload_id.nil? }).to be(true)
  end

  it "partitions retention by status so success and failed are kept independently" do
    n = CastLogCompactWorker::RETENTION_PER_GROUP
    base = 1.hour.ago
    (n + 2).times { |i| make_cast_log(spell: spell, status: :success, started_at: base + i.seconds) }
    (n + 3).times { |i| make_cast_log(spell: spell, status: :failed,  started_at: base + (100 + i).seconds) }

    described_class.new.perform

    expect(spell.cast_logs.success.where.not(payload_id: nil).count).to eq(n)
    expect(spell.cast_logs.failed.where.not(payload_id: nil).count).to eq(n)
  end

  it "is a no-op when nothing exceeds the retention limit" do
    n = CastLogCompactWorker::RETENTION_PER_GROUP
    n.times { |i| make_cast_log(spell: spell, status: :success, started_at: 1.hour.ago + i.seconds) }

    expect { described_class.new.perform }.not_to change(CastLogPayload, :count)
  end
end
