require "rails_helper"

RSpec.describe Arcana::Casting do
  let(:user) { create(:user) }

  def run(code, spell: nil)
    described_class.call(user, code, {}, spell: spell)
  end

  describe "a monitor refresh from inside a spell" do
    it "takes its content block and refreshes once the run ends", :aggregate_failures do
      calls = []
      allow(described_class).to(receive(:run_invocation).and_wrap_original { |orig, usr, scope, data, **kw|
        next (calls << data) && [] if scope.to_s == "monitor"

        orig.call(usr, scope, data, **kw)
      })

      exe = run(
        <<~ARCANA,
          a = Universal.invoke("monitor", {
            b = Keyval.new("monitor", "upcoming")::Keyval
          })::Vow
        ARCANA
      )

      expect(exe.cast_log.reload.status).to eq("success")
      expect(calls.map { |data| data.to_h.with_indifferent_access[:monitor] }).to eq(["upcoming"])
    end
  end

  describe "stopping from inside a block" do
    it "ends quietly even when the line holding it casts to something else", :aggregate_failures do
      exe = run(
        <<~ARCANA,
          a = Universal.try({
            b = nothere.get("x")::Any
          }, {
            c = Universal.exit()::Any
          })::Hash
          d = Universal.print("after")::String
        ARCANA
      )

      expect(exe.cast_log.reload.status).to eq("success")
      expect(exe.ctx[:output]).to be_empty
    end
  end

  describe "reporting an error and carrying on" do
    let(:spell) { create(:spell, user: user, name: "Guesses") }

    it "sends the caught error itself, from the line that raised, and runs the rest", :aggregate_failures do
      exe = run(
        <<~ARCANA,
          a = Universal.try({
            b = nothere.get("x")::Any
          }, {
            c = Universal.reportError("Asking for the estimate")::Boolean
          })::Any
          d = Universal.print("after")::String
        ARCANA
        spell: spell,
      )

      report = ErrorReport.sole
      expect(exe.cast_log.reload.status).to eq("success")
      expect(exe.ctx[:output]).to eq(["after"])
      expect(report).to have_attributes(section: "arcana:spell:#{spell.id}", tag: "spell", error_class: "Arcana::CastError")
      expect(report.message).to include("reported an error", "Asking for the estimate")
      expect(report.extra).to include("cast_log_id" => exe.cast_log.id, "line" => "b")
    end

    it "takes its text as the error outside a catch", :aggregate_failures do
      exe = run(
        <<~ARCANA,
          a = Universal.reportError("No estimate came back")::Boolean
          b = Universal.print("after")::String
        ARCANA
        spell: spell,
      )

      expect(exe.cast_log.reload.status).to eq("success")
      expect(exe.ctx[:output]).to eq(["after"])
      expect(ErrorReport.sole.message).to include("No estimate came back")
    end

    it "has nothing to send outside a catch with no text" do
      exe = run("a = Universal.reportError()::Boolean", spell: spell)

      expect(exe.cast_log.reload.status).to eq("failed")
    end

    it "sends nothing for a try that never raised" do
      run(
        <<~ARCANA,
          a = Universal.try({
            b = Universal.print("fine")::String
          }, {
            c = Universal.reportError()::Boolean
          })::Any
        ARCANA
        spell: spell,
      )

      expect(ErrorReport.count).to eq(0)
    end
  end

  describe "a spell that raises" do
    it "is a row on the errors page, grouped by its spell", :aggregate_failures do
      spell = create(:spell, user: user, name: "Breaks")
      exe = run("a = nothere.get(\"x\")::Any", spell: spell)

      report = ErrorReport.sole
      expect(exe.cast_log.reload.status).to eq("failed")
      expect(report).to have_attributes(section: "arcana:spell:#{spell.id}", tag: "spell", user_id: user.id)
      expect(report.extra).to include("cast_log_id" => exe.cast_log.id, "line" => "a")
    end
  end
end
