require "rails_helper"

RSpec.describe Arcana::Runes::Agenda, type: :service do
  let(:user) { create(:user) }
  let(:casting_stub) {
    Class.new {
      attr_reader :user, :ctx

      def initialize(user)
        @user = user
        @ctx = nil
      end
    }.new(user)
  }

  subject(:methods) { described_class.new(casting_stub) }

  describe "#find — soft lookup for voice/text inputs" do
    let!(:ours) { user.agendas.create!(name: "Ours 💕", parameterized_name: "ours") }
    let!(:tasks) { user.agendas.create!(name: "Tasks", parameterized_name: "tasks") }

    it "resolves by parameterized name, substring, any case, or exact name" do
      expect(methods.find("ours")).to eq(ours)
      expect(methods.find("our")).to eq(ours)
      expect(methods.find("OURS")).to eq(ours)
      expect(methods.find("Tasks")).to eq(tasks)
    end

    it "returns nil for blank/empty input" do
      expect(methods.find(nil)).to be_nil
      expect(methods.find("")).to be_nil
      expect(methods.find("   ")).to be_nil
    end

    it "returns nil when nothing matches" do
      expect(methods.find("zzzzznothing")).to be_nil
    end
  end
end
