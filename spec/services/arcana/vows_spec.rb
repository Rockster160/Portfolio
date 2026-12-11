require "rails_helper"

RSpec.describe Arcana::Vows do
  let(:user) { create(:user) }

  before do
    allow(::Arcana).to receive(:invoke).and_return(true)
  end

  def vow!(execute_at)
    Vow.create!(user: user, invoke: "monitor", execute_at: execute_at, data: {})
  end

  def broadcasts
    have_received(:invoke).with(user, :vow, any_args)
  end

  describe ".broadcast" do
    it "stays quiet when an immediate vow is made or completed" do
      vow = vow!(Time.current)

      described_class.broadcast(vow, :created)
      described_class.broadcast(vow, :completed)

      expect(::Arcana).not_to broadcasts
    end

    it "still announces an immediate vow being released" do
      described_class.broadcast(vow!(Time.current), :released)

      expect(::Arcana).to broadcasts.once
    end

    it "announces a timed vow being made and completed" do
      vow = vow!(1.hour.from_now)

      described_class.broadcast(vow, :created)
      described_class.broadcast(vow, :completed)

      expect(::Arcana).to broadcasts.twice
    end
  end

  describe "running an immediate vow" do
    it "does not set off the vow attunements" do
      vow!(1.second.ago)

      VowRunnerWorker.new.execute_continually(user)

      expect(::Arcana).to have_received(:invoke).with(user, "monitor", any_args)
      expect(::Arcana).not_to broadcasts
    end
  end
end
