RSpec.describe CastLogArchiveWorker, type: :worker do
  let(:user) { FactoryBot.create(:user, phone: "5559990101") }
  let(:spell) {
    Spell.create!(user: user, name: "Archive Subject", attunement: "incant:arc", code: "// noop", enabled: true)
  }

  def make_cast_log(started_at:, status: :success, with_payload: false)
    payload = with_payload ? CastLogPayload.create!(code: "x", input_data: {}, ctx: {}) : nil
    CastLog.create!(
      user: user, spell: spell, status: status, auth_type: :invoke, invoked_scope: "incant",
      started_at: started_at, finished_at: started_at + 0.25.seconds, payload: payload
    )
  end

  it "moves cast logs older than the retention window into the archive, intact" do
    started = (described_class::RETENTION + 3.days).ago.change(usec: 0)
    old = make_cast_log(started_at: started, status: :failed, with_payload: true)
    older = make_cast_log(started_at: (described_class::RETENTION + 5.days).ago)
    recent = make_cast_log(started_at: 1.hour.ago)

    expect { described_class.new.perform }.to(
      change(CastLogArchive, :count).by(2).and(change(CastLogPayload, :count).by(-1)),
    )

    expect(CastLog.exists?(old.id)).to be(false)
    expect(CastLog.exists?(older.id)).to be(false)
    expect(CastLog.exists?(recent.id)).to be(true)
    expect(CastLog.count + CastLogArchive.count).to eq(3)

    archived = CastLogArchive.find(old.id)
    expect(archived.started_at).to be_within(0.001.seconds).of(started)
    expect(archived.finished_at).to be_within(0.001.seconds).of(old.finished_at)
    expect(archived.created_at).to be_present
    expect(archived).to have_attributes(
      user_id: user.id, spell_id: spell.id, status: "failed", auth_type: "invoke", invoked_scope: "incant",
    )
  end

  it "is idempotent - a second run neither duplicates nor raises" do
    make_cast_log(started_at: (described_class::RETENTION + 1.day).ago)
    described_class.new.perform

    expect { described_class.new.perform }.not_to change(CastLogArchive, :count)
  end

  it "accepts a shorter retention for backfilling" do
    make_cast_log(started_at: 3.days.ago)

    expect { described_class.new.perform }.not_to change(CastLogArchive, :count)
    expect { described_class.new.perform(1) }.to change(CastLogArchive, :count).by(1)
  end

  it "does not run while another archive pass holds the lock" do
    make_cast_log(started_at: (described_class::RETENTION + 1.day).ago)
    allow(User).to receive(:advisory_lock_exists?).with("cast_log_archive_worker").and_return(true)

    expect { described_class.new.perform }.not_to change(CastLogArchive, :count)
  end
end
