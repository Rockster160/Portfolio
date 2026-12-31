require "rails_helper"

# A closed list of real URLs, for the same reason `cast_sigil` refuses
# to invent a sigil name: a guessed URL fails silently. A link to a path
# that isn't routed looks exactly like a working one until it's tapped.
RSpec.describe Familiar::AppPages do
  let(:owner) { User.me }
  let(:other) { create(:user) }

  describe "what everyone gets" do
    it "hands over the links page, since that's the one with no other way in" do
      page = described_class.for_user(other).find { |p| p[:name] == :links }

      expect(page[:url]).to end_with("/chores/links")
      expect(described_class.for_user(other).pluck(:url)).to all(start_with("http"))
    end

    # The whole reason this is a closed list. Compared against the route set
    # rather than `recognize_path`, which can't evaluate a constraint without a
    # real request and so reports /system as unroutable.
    it "points every url at a path the app actually routes" do
      routed = Rails.application.routes.routes.to_set { |r|
        r.path.spec.to_s.sub(/\(\.:format\)\z/, "")
      }

      described_class.for_user(owner).each { |page|
        path = URI.parse(page[:url]).path
        expect(routed).to include(path), "#{page[:name]} points at #{path}, which isn't routed"
      }
    end
  end

  it "links each of their own boards by name, and nobody else's" do
    board = other.quest_boards.create!(name: "30-Day Calisthenics", kind: :trainer)
    create(:user).quest_boards.create!(name: "Theirs")

    boards = described_class.for_user(other).select { |page| page[:url].match?(%r{/quests/\d+\z}) }

    expect(boards.pluck(:name)).to eq(["30-Day Calisthenics"])
    expect(boards.first[:url]).to end_with("/quests/#{board.id}")
  end

  # The kitchen is routed on the Familiar's host only, so a link on the main
  # host would 404.
  it "links the kitchen pages on the Familiar's own host" do
    pages = described_class.for_user(other).index_by { |page| page[:name] }

    expect(URI.parse(pages[:kitchen_manage][:url]).host).to start_with("familiar.")
    expect(pages[:kitchen_manage][:url]).to end_with("/kitchen/settings")
    expect(URI.parse(pages[:links][:url]).host).not_to start_with("familiar.")
  end

  # /system is behind MeConstraint. Offering it to someone who'd be bounced is
  # worse than not mentioning it, because they can see it and can't use it.
  it "offers system dashboards to the owner only, and nothing to nobody", :aggregate_failures do
    expect(described_class.for_user(owner).pluck(:name)).to include(:system)
    expect(described_class.for_user(other).pluck(:name)).not_to include(:system)
    expect(described_class.for_user(nil)).to eq([])
  end

  describe "as a context section" do
    it "rides in the full context for the user it was built for" do
      convo = other.conversations.create!(mode: :familiar, last_message_at: Time.current)

      names = Familiar::Context.full(other, convo)[:app_pages].pluck(:name)

      expect(names).to include(:links, :chores)
      expect(names).not_to include(:system)
    end
  end
end
