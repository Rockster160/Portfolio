require "rails_helper"

RSpec.describe Arcana::Runes::Vow do
  describe "search" do
    let(:user) { User.me }

    def create_vow(scope, execute_at:, data: {})
      ::Arcana::Vows.add_vow(user, execute_at, scope, data)
      user.vows.not_started.where(invoke: scope).order(created_at: :desc).first!
    end

    def run(code)
      ::Arcana.cast(user, code).ctx[:vars]
    end

    it "returns pending vows matching a scope without raising on Array#page" do
      s_now = create_vow("whisper-hungry-check", execute_at: 1.hour.from_now)
      s_later = create_vow("whisper-hungry-check", execute_at: 4.hours.from_now)
      _other = create_vow("whisper-notify", execute_at: 2.hours.from_now)

      vars = run(<<~'ARCANA')
        results = Vow.search("whisper-hungry-check", 25, "ASC")::Array
        count = results.length()::Numeric
      ARCANA

      expect(vars[:count][:value]).to eq(2)
      expect(vars[:results][:value].map { |r| r[:id] }).to contain_exactly(s_now.id, s_later.id)
    end

    it "returns ascending or descending by execute_at" do
      s_early = create_vow("whisper-hungry-check", execute_at: 1.hour.from_now)
      s_late = create_vow("whisper-hungry-check", execute_at: 5.hours.from_now)

      asc = run(<<~'ARCANA')
        results = Vow.search("whisper-hungry-check", 25, "ASC")::Array
      ARCANA
      desc = run(<<~'ARCANA')
        results = Vow.search("whisper-hungry-check", 25, "DESC")::Array
      ARCANA

      expect(asc[:results][:value].map { |r| r[:id] }).to eq([s_early.id, s_late.id])
      expect(desc[:results][:value].map { |r| r[:id] }).to eq([s_late.id, s_early.id])
    end

    it "clamps the limit and respects it" do
      3.times { |i| create_vow("whisper-hungry-check", execute_at: (i + 1).hours.from_now) }

      vars = run(<<~'ARCANA')
        results = Vow.search("whisper-hungry-check", 2, "ASC")::Array
        count = results.length()::Numeric
      ARCANA

      expect(vars[:count][:value]).to eq(2)
    end

    it "returns an empty array when no vows match" do
      vars = run(<<~'ARCANA')
        results = Vow.search("nonexistent-scope", 25, "ASC")::Array
        count = results.length()::Numeric
      ARCANA

      expect(vars[:count][:value]).to eq(0)
    end
  end

  describe "release by tag" do
    let(:user) { User.me }

    def create_vow(tag, execute_at: 2.hours.from_now)
      ::Arcana::Vows.add_vow(user, execute_at, "whisper-notify", { tag: tag, title: "Test", body: "" })
      user.vows.not_started.where(invoke: "whisper-notify").order(created_at: :desc).first!
    end

    it "releases all pending vows with matching scope and tag" do
      s1 = create_vow("whisper-outside")
      s2 = create_vow("whisper-outside")
      s3 = create_vow("whisper-napping") # different tag

      code = <<~ARCANA
        result = Vow.releaseByTag("whisper-notify", "whisper-outside")::Boolean
      ARCANA

      ::Arcana.cast(user, code)

      expect(Vow.exists?(s1.id)).to be false
      expect(Vow.exists?(s2.id)).to be false
      expect(Vow.exists?(s3.id)).to be true
    end

    it "does not error when no matching vows exist" do
      code = <<~ARCANA
        result = Vow.releaseByTag("whisper-notify", "nonexistent")::Boolean
      ARCANA

      expect { ::Arcana.cast(user, code) }.not_to raise_error
    end
  end
end
