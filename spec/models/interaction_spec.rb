require "rails_helper"
require Rails.root.join("lib/sidekiq_interaction_middleware")

RSpec.describe Interaction do
  let(:user) { create(:user) }

  describe ".open" do
    it "writes nothing for a request that changed nothing" do
      expect { described_class.open(user, source: :app) { nil } }.not_to change(described_class, :count)
    end

    it "joins the one already open, filling a label only where there was none", :aggregate_failures do
      described_class.open(user, source: :board) { |outer|
        described_class.open(user, source: :words, label: "turn on the fan") { |inner|
          expect(inner).to be(outer)
        }
        expect(outer).to have_attributes(source: "board", label: "turn on the fan")
      }
    end

    it "is written again after a rollback took the first write with it" do
      described_class.open(user, source: :app) { |interaction|
        described_class.transaction(requires_new: true) {
          ActionEvent.create!(user: user, name: "Gone", timestamp: Time.current, data: {})
          raise ActiveRecord::Rollback
        }
        ActionEvent.create!(user: user, name: "Kept", timestamp: Time.current, data: {})

        expect(interaction.reload.effects.map(&:label)).to eq(["Kept log"])
      }
    end
  end

  describe ".start" do
    it "nests a new one under the open one, written only when it is", :aggregate_failures do
      described_class.open(user, source: :app) { |outer|
        described_class.start(user, source: :buddy, label: "log Shower") {
          ActionEvent.create!(user: user, name: "Shower", timestamp: Time.current, data: {})
        }
        child = described_class.find_by!(label: "log Shower")

        expect(child.parent).to eq(outer)
        expect(child).to be_direct
      }
    end
  end

  describe "executions" do
    it "opens a background one for a run with nothing open" do
      execution = Jil::Executor.call(user, "", {}, auth: :cron).execution

      expect(execution.interaction).to have_attributes(source: "cron", kind: "indirect")
    end

    it "joins the one open" do
      execution = described_class.open(user, source: :words, label: "lights") {
        Jil::Executor.call(user, "", {}, auth: :words).execution
      }

      expect(execution.interaction).to have_attributes(source: "words", label: "lights")
    end

    it "leaves the action's name to the action when a listener fires inside it", :aggregate_failures do
      task = create(:task, user: user, name: "All Lists Auto Remover", code: "")
      fired, ran = [:trigger, :run].map { |auth|
        described_class.open(user, source: :app) {
          Jil::Executor.call(user, "", {}, task: task, auth: auth).execution
        }
      }

      expect(fired.interaction.label).to be_nil
      expect(ran.interaction.label).to eq("All Lists Auto Remover")
    end
  end

  describe "Sidekiq" do
    let(:client) { SidekiqInteractionMiddleware::Client.new }
    let(:server) { SidekiqInteractionMiddleware::Server.new }

    it "runs a job enqueued now inside the interaction that enqueued it" do
      job = {}
      opened = described_class.open(user, source: :app) { |interaction|
        client.call(nil, job, nil, nil) { nil }
        interaction
      }

      ran_in = nil
      server.call(nil, job, nil) { ran_in = described_class.current }
      expect(ran_in).to eq(opened)
    end

    it "gives a job scheduled for later a background interaction of its own", :aggregate_failures do
      job = { "at" => 1.hour.from_now.to_f }
      opened = described_class.open(user, source: :app) { |interaction|
        client.call(nil, job, nil, nil) { nil }
        interaction
      }

      ran_in = nil
      server.call(nil, job, nil) { ran_in = described_class.current }
      expect(ran_in).not_to eq(opened)
      expect(ran_in).to have_attributes(kind: "indirect", parent: opened)
    end
  end

  describe "a scheduled fire" do
    it "runs an immediate trigger as part of what armed it and a later one on its own", :aggregate_failures do
      armed = described_class.open(user, source: :words, label: "plan") { |interaction|
        ScheduledTrigger.create!(user: user, trigger: :now_one, execute_at: Time.current, data: {})
        ScheduledTrigger.create!(user: user, trigger: :later_one, execute_at: 1.minute.from_now, data: {})
        interaction
      }
      seen = {}
      allow(Jil).to receive(:trigger) { |_user, trigger, *| seen[trigger.to_sym] = described_class.current }

      travel(2.minutes) { JilRunnerWorker.new.execute_continually(user) }

      expect(seen[:now_one]).to eq(armed)
      expect(seen[:later_one]).to have_attributes(kind: "indirect", source: "timer", parent: armed)
    end
  end
end
