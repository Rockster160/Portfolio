require "rails_helper"

RSpec.describe Arcana::Runes::String do
  let(:user) { FactoryBot.create(:user) }

  describe ".hmac" do
    it "is the hex HMAC-SHA256 of the string, keyed with the argument" do
      code = <<~ARCANA
        body = String.new("hello")::String
        digest = body.hmac("key")::String
        out = Universal.return(digest)::String
      ARCANA

      expect(::Arcana.cast(user, code).result).to eq(
        OpenSSL::HMAC.hexdigest("SHA256", "key", "hello"),
      )
    end
  end
end
