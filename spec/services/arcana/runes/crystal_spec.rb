RSpec.describe "Arcana Crystal Operations" do
  include ActiveJob::TestHelper

  let(:user) { User.me }
  let(:execute) { ::Arcana.cast(user, code, {}) }
  let(:ctx) { execute.ctx }

  describe "Crystal.clear removes a subkey" do
    let(:code) {
      <<~'ARCANA'
        a1 = Crystal.write("test_ns", "foo", "bar")::Any
        a2 = Crystal.write("test_ns", "other", "keep")::Any
        a3 = Crystal.clear("test_ns", "foo")::Boolean
        a4 = Crystal.read("test_ns", "foo")::Any
        a5 = Crystal.read("test_ns", "other")::String
      ARCANA
    }

    after { user.crystals.find_by(key: "test_ns")&.destroy }

    it "deletes the specified subkey and leaves others" do
      expect(ctx[:error]).to be_blank
      expect(ctx.dig(:vars, :a4, :value)).to be_nil
      expect(ctx.dig(:vars, :a5, :value)).to eq("keep")
    end
  end

  describe "Crystal.clear after Crystal.write in the same cast" do
    let(:code) {
      <<~'ARCANA'
        test_data = Hash.new({
          a1 = Keyval.new("name", "Slime")::Keyval
          a2 = Keyval.new("est", 1440)::Keyval
        })::Hash
        a3 = Crystal.write("test_ns", "current", test_data)::Any
        a4 = Crystal.read("test_ns", "current")::Hash
        a5 = Crystal.clear("test_ns", "current")::Boolean
        a6 = Crystal.read("test_ns", "current")::Any
      ARCANA
    }

    after { user.crystals.find_by(key: "test_ns")&.destroy }

    it "deletes the key that was just set" do
      expect(ctx[:error]).to be_blank
      # Verify it was set
      expect(ctx.dig(:vars, :a4, :value)).to be_present
      # Verify it was deleted
      expect(ctx.dig(:vars, :a6, :value)).to be_nil
    end
  end

  describe "Crystal.clear with no subkey destroys the entire crystal" do
    let(:code) {
      <<~'ARCANA'
        a1 = Crystal.write("test_del_all", "foo", "bar")::Any
        a2 = Crystal.clear("test_del_all", "")::Boolean
        a3 = Crystal.read("test_del_all", "foo")::Any
      ARCANA
    }

    after { user.crystals.find_by(key: "test_del_all")&.destroy }

    it "destroys every key in the crystal" do
      expect(ctx[:error]).to be_blank
      expect(ctx.dig(:vars, :a3, :value)).to be_nil
    end
  end
end
