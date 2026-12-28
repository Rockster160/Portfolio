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

  describe "#agenda_notify_summary" do
    let(:user) { create(:user) }
    let(:agenda) { create(:agenda, user: user) }

    before { allow(helper).to receive_messages(current_user: user, agenda_item_kinds: [:task, :event]) }

    def summary(**switches)
      setting = AgendaNotificationSetting.new(user: user, agenda: agenda, **switches)
      helper.agenda_notify_summary(agenda, setting)
    end

    def no_items
      { notify_task_oneoff: false, notify_task_recurring: false, notify_event_oneoff: false, notify_event_recurring: false }
    end

    it "names whichever side of the switches is shorter", :aggregate_failures do
      expect(summary).to eq("All")
      expect(summary(notify_event_recurring: false)).to eq("All but repeating events")
      expect(summary(notify_task_oneoff: false, notify_task_recurring: false, notify_answers: false)).to eq("Only events")
      expect(summary(**no_items)).to eq("Only invite answers")
      expect(summary(**no_items, notify_answers: false)).to eq("Off")
    end

    it "counts invocations for those who have them", :aggregate_failures do
      expect(summary(notify_invocation_oneoff: true)).to eq("All")
      allow(helper).to receive(:agenda_item_kinds).and_return([:task, :event, :invocation])
      expect(summary).to eq("All but invocations")
    end

    it "goes by events alone on a Google calendar" do
      agenda.source = :google

      expect(summary(**no_items)).to eq("Off")
    end

    it "counts answers for someone who can only look, who can still be asked to its events" do
      viewer = create(:user)
      agenda.agenda_shares.create!(user: viewer, permission: :viewer)
      allow(helper).to receive(:current_user).and_return(viewer)

      expect(summary(**no_items)).to eq("Only invite answers")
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
