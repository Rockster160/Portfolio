require "rails_helper"
require Rails.root.join("lib/sidekiq_interaction_middleware")

RSpec.describe Interaction do
  let(:user) { create(:user) }

  describe ".open" do
    it "writes nothing for a request that changed nothing" do
      expect { described_class.open(user, source: :app) { nil } }.not_to change(described_class, :count)
    end

    it "joins the one already open, filling a label only where there was none", :aggregate_failures do
      described_class.open(user, source: :hearth) { |outer|
        described_class.open(user, source: :words, label: "turn on the fan") { |inner|
          expect(inner).to be(outer)
        }
        expect(outer).to have_attributes(source: "hearth", label: "turn on the fan")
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
        described_class.start(user, source: :familiar, label: "log Shower") {
          ActionEvent.create!(user: user, name: "Shower", timestamp: Time.current, data: {})
        }
        child = described_class.find_by!(label: "log Shower")

        expect(child.parent).to eq(outer)
        expect(child).to be_direct
      }
    end
  end

  describe "cast_logs" do
    it "opens a background one for a run with nothing open" do
      cast_log = ::Arcana.cast(user, "", {}, auth: :prophecy).cast_log

      expect(cast_log.interaction).to have_attributes(source: "prophecy", kind: "indirect")
    end

    it "joins the one open" do
      cast_log = described_class.open(user, source: :words, label: "lights") {
        ::Arcana.cast(user, "", {}, auth: :words).cast_log
      }

      expect(cast_log.interaction).to have_attributes(source: "words", label: "lights")
    end

    it "leaves the action's name to the action when an attunement fires inside it", :aggregate_failures do
      spell = create(:spell, user: user, name: "All Lists Auto Remover", code: "")
      invoked, cast = [:invoke, :cast].map { |auth|
        described_class.open(user, source: :app) {
          ::Arcana.cast(user, "", {}, spell: spell, auth: auth).cast_log
        }
      }

      expect(invoked.interaction.label).to be_nil
      expect(cast.interaction.label).to eq("All Lists Auto Remover")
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

  describe "a vow coming due" do
    it "runs an immediate vow as part of what made it and a later one on its own", :aggregate_failures do
      armed = described_class.open(user, source: :words, label: "plan") { |interaction|
        Vow.create!(user: user, invoke: :now_one, execute_at: Time.current, data: {})
        Vow.create!(user: user, invoke: :later_one, execute_at: 1.minute.from_now, data: {})
        interaction
      }
      seen = {}
      allow(Arcana).to receive(:invoke) { |_user, scope, *| seen[scope.to_sym] = described_class.current }

      travel(2.minutes) { VowRunnerWorker.new.execute_continually(user) }

      expect(seen[:now_one]).to eq(armed)
      expect(seen[:later_one]).to have_attributes(kind: "indirect", source: "timer", parent: armed)
    end
  end
end
