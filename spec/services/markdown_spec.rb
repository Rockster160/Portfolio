require "rails_helper"

RSpec.describe Markdown do
  def html(text) = described_class.new(text).to_html.to_s

  describe "[hicon <name>]" do
    let(:user)      { create(:user) }
    let(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let(:tiny_png_url) {
      "data:image/png;base64," \
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
    }

    before do
      user.update!(chore_household: household)
      HouseholdIcon.create!(
        chore_household:  household,
        uploaded_by_user: user,
        name:             "Whisper",
        image_data:       tiny_png_url,
      )
    end

    it "resolves a name case-insensitively, and renders ❌ for an unknown name or no user" do
      out = described_class.new("[hicon whisper]", user: user).to_html.to_s
      expect(out).to include("<img", tiny_png_url)

      missing = described_class.new("[hicon nope]", user: user).to_html.to_s
      expect(missing).to include("❌")
      expect(missing).not_to include("<img")

      expect(described_class.new("[hicon Whisper]").to_html.to_s).to include("❌")
    end
  end

  describe "[hicon:ID]" do
    let(:user)          { create(:user) }
    let(:household)     { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let(:other_user)    { create(:user) }
    let(:other_house)   { ChoreHousehold.create!(name: "Away", owner_user: other_user) }
    let(:tiny_png_url) {
      "data:image/png;base64," \
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAfbLI3wAAAABJRU5ErkJggg=="
    }
    let!(:icon) {
      user.update!(chore_household: household)
      HouseholdIcon.create!(
        chore_household:  household,
        uploaded_by_user: user,
        name:             "Whisper",
        image_data:       tiny_png_url,
      )
    }

    it "resolves an id within the viewer's household only" do
      out = described_class.new("[hicon:#{icon.id}]", user: user).to_html.to_s
      expect(out).to include("<img", tiny_png_url, 'alt="Whisper"')

      missing = described_class.new("[hicon:999999]", user: user).to_html.to_s
      expect(missing).to include("❌")
      expect(missing).not_to include("<img")

      other_user.update!(chore_household: other_house)
      foreign = described_class.new("[hicon:#{icon.id}]", user: other_user).to_html.to_s
      expect(foreign).to include("❌")
      expect(foreign).not_to include(tiny_png_url)

      expect(described_class.new("[hicon:#{icon.id}]").to_html.to_s).to include("❌")
    end
  end

  describe "[ticon:ti-*]" do
    it "renders a Tabler icon <i> element, and only for a ti- class" do
      expect(described_class.new("[ticon:ti-broom]").to_html.to_s).to include('class="ti ti-broom"')
      clock = described_class.new("[ticon:ti-fa-clock_o]").to_html.to_s
      expect(clock).to include('class="ti ti-fa-clock_o"')

      ["[ticon:evil-class]", "[ticon:broom]"].each { |text|
        out = described_class.new(text).to_html.to_s
        expect(out).to include(text)
        expect(out).not_to include("class=\"ti")
      }
    end
  end

  describe "ordered lists" do
    it "does not wrap a single numbered line or a leading number in <ol>" do
      ["1. milk", "2 eggs", "3) party hats"].each { |text| expect(html(text)).not_to include("<ol>"), text }
    end

    it "wraps two or more consecutive numbered lines in <ol>" do
      out = html("1. milk\n2. eggs")
      expect(out).to include("<ol>")
      expect(out).to include("<li>milk</li>")
      expect(out).to include("<li>eggs</li>")
    end
  end

  describe "block quotes" do
    it "renders a run of quoted lines as one quote, with the soft wraps joined up" do
      out = html("> I built the backfill tooling\n> first. Backfilling tables with millions\n> of rows one script at a time is how you end up half-migrated.")
      expect(out.scan("<blockquote>").size).to eq(1)
      expect(out).to include("backfill tooling first. Backfilling tables with millions of rows")
    end

    it "keeps a blank quoted line as the break between two quoted paragraphs" do
      out = html("> One thing.\n>\n> Another thing.")
      expect(out.scan("<blockquote>").size).to eq(1)
      expect(out).to match(%r{One thing\.(<br\s*/?>){2}Another thing\.})
    end

    it "leaves two quotes with ordinary text between them as two quotes" do
      out = html("> First.\n\nSomething said.\n\n> Second.")
      expect(out.scan("<blockquote>").size).to eq(2)
    end
  end

  describe "drawers" do
    it "folds the lines between `+++ Title` and `+++` into a closed drawer" do
      out = html("Before\n+++ Setup\nDeal seven cards.\n+++\nAfter")
      expect(out).to include("<summary>Setup</summary>", "Deal seven cards.")
      expect(out).to match(/<details class="md-drawer">/)
      expect(out).not_to include("+++")
    end

    it "starts the drawer open when it is opened with `+++v`" do
      expect(html("+++v Setup\nDeal.\n+++")).to match(/<details[^>]* open="open"/)
      expect(html("+++ Setup\nDeal.\n+++")).not_to include("open=")
    end

    it "renders markdown inside the drawer and in its title" do
      text = "+++ Setup for **4**\n# Board\n- one\n- two\n\n> careful\n\n```\n+++\n```\n+++"
      out = html(text)
      expect(out).to include("<summary>Setup for <strong>4</strong></summary>")
      expect(out).to include("<h1>Board</h1>", "<li>one</li>", "<blockquote>careful</blockquote>")
      expect(out).to match(%r{<codeblock[^>]*>\+\+\+</codeblock>.*</details>}m)
    end

    it "nests a drawer inside another" do
      out = html("+++ Outer\nA\n+++v Inner\nB\n+++\nC\n+++")
      expect(out.scan("<details").size).to eq(2)
      expect(out).to match(%r{<summary>Outer</summary>.*<summary>Inner</summary>.*B.*</details>.*C.*</details>}m)
    end

    it "leaves an unclosed drawer, and one inside a code fence, as written" do
      expect(html("+++ Setup\nDeal.")).not_to include("<details")
      expect(html("```\n+++ Setup\nDeal.\n+++\n```")).not_to include("<details")
    end

    it "still finds a drawer after code that opens and closes on one line" do
      expect(html("run ```ls``` first\n+++ Setup\nDeal.\n+++")).to include("<summary>Setup</summary>")
    end

    it "escapes html in the drawer the same as outside it" do
      out = html("+++ <b>x</b>\n<script>alert(1)</script>\n+++")
      expect(out).not_to include("<script>", "<b>")
    end

    it "adds no line breaks around the drawer" do
      expect(html("Before\n+++ Setup\nDeal.\n+++\nAfter")).not_to match(%r{<br>\s*<details|</details>\s*<br>})
    end
  end
end
