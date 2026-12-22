require "rails_helper"

RSpec.describe AgendasHelper, type: :helper do
  describe "#location_is_url?" do
    it "matches only http(s) URLs, tolerating whitespace and case" do
      {
        "http://example.com"       => true,
        "https://example.com/path" => true,
        "HTTPS://EXAMPLE.com"      => true,
        "  https://example.com  "  => true,
        "example.com"              => false,
        "123 Main St, Anytown, CA" => false,
        "Joe's Place"              => false,
        nil                        => false,
        ""                         => false,
        "   "                      => false,
      }.each { |location, expected|
        expect(helper.location_is_url?(location)).to be(expected), location.inspect
      }
    end
  end

  describe "#sw_cache_version" do
    it "moves when only the markup of a page the worker keeps does", :aggregate_failures do
      allow(AgendasHelper).to receive(:page_digest).and_return("before")
      before = helper.sw_cache_version
      allow(AgendasHelper).to receive(:page_digest).and_return("after")

      expect(helper.sw_cache_version).not_to eq(before)
      expect(AgendasHelper::PAGE_TEMPLATES).to include(
        "app/views/agendas/**/*.erb",
        "app/views/agenda_people/**/*.erb",
        "app/views/agenda_accounts/**/*.erb",
      )
    end
  end
end
