RSpec.describe Arcana::Runes::Sms do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  describe "schema registration" do
    it "validates Sms.deliver against the schema" do
      code = "ok = Sms.deliver(\"hi\")::Boolean\n"
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end
  end

  describe "#deliver" do
    let(:code) {
      <<~ARCANA
        ok = Sms.deliver("hello there")::Boolean
      ARCANA
    }

    it "enqueues an SMS to the executing user's phone" do
      allow(user).to receive(:phone).and_return("3855551234")
      expect(::SmsWorker).to receive(:perform_async).with("3855551234", "hello there")

      expect_successful_arcana

      expect(ctx[:vars][:ok][:value]).to eq(true)
    end

    context "when the user has no phone" do
      before { allow(user).to receive(:phone).and_return("") }

      it "does not enqueue and returns false" do
        expect(::SmsWorker).not_to receive(:perform_async)

        expect_successful_arcana

        expect(ctx[:vars][:ok][:value]).to eq(false)
      end
    end

    context "when the message is blank" do
      let(:code) {
        <<~ARCANA
          ok = Sms.deliver("")::Boolean
        ARCANA
      }

      it "does not enqueue and returns false" do
        expect(::SmsWorker).not_to receive(:perform_async)

        expect_successful_arcana

        expect(ctx[:vars][:ok][:value]).to eq(false)
      end
    end
  end
end
