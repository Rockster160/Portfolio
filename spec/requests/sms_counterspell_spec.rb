require "rails_helper"

RSpec.describe IndexController, type: :controller do
  describe "POST #talk — counterspell on an :sms invocation" do
    let!(:user) { create(:user, phone: "5550009999") }

    let(:sms_params) {
      { "From" => "+15550009999", "To" => "+15555550001", "Body" => "chore washed dishes" }
    }

    before do
      allow(::Incantation).to receive(:speak).and_return([nil, nil])
      allow(::Notify).to receive(:say)
    end

    # rspec-mocks' verify_partial_doubles trips on Ruby 3 kwargs separation
    # when stubbing Arcana.invoke directly — patch the underlying casting.
    def stub_invoke(returning:)
      allow(::Arcana::Casting).to receive(:invoke) { |_u, _scope, _data, **_kw| returning }
    end

    it "skips Incantation.speak when an :sms spell calls counterspell" do
      stopped_spell = instance_double(Spell, counterspelled?: true)
      stub_invoke(returning: [stopped_spell])

      post :talk, params: sms_params

      expect(response).to have_http_status(:ok)
      expect(::Incantation).not_to have_received(:speak)
    end

    it "still calls Incantation.speak when no :sms spell counterspells, or none match" do
      [[instance_double(Spell, counterspelled?: false)], []].each do |spells|
        stub_invoke(returning: spells)

        post :talk, params: sms_params

        expect(response).to have_http_status(:ok)
      end
      expect(::Incantation).to have_received(:speak).with(user, "chore washed dishes").twice
    end
  end
end
