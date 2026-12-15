require "rails_helper"

RSpec.describe Markdown do
  def html(text) = described_class.new(text).to_html.to_s

  describe "[arcana:ID]" do
    it "leaves a block for the browser to fill from the spell, carrying its params" do
      out = html("Filaments\n\n[arcana:309?name=PLA&do=set]")

      expect(out).to include('<div class="md-arcana" data-arcana-src="/arcana/scrolls/309.json?name=PLA&amp;do=set"></div>')
      expect(out).not_to include("[arcana:")
    end

    it "stays as written when embeds are off, so a spell can't load itself" do
      out = described_class.new("[arcana:309]", embeds: false).to_html.to_s

      expect(out).to include("[arcana:309]")
      expect(out).not_to include("md-arcana")
    end
  end

  describe "links" do
    it "opens a path on this site in place and anything else in a new tab" do
      out = html("[Pinout](/pages/61) and [docs](https://example.com)")

      expect(out).to include('<a href="/pages/61">Pinout</a>')
      expect(out).to include('<a href="https://example.com" target="_blank">docs</a>')
    end
  end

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

  describe "images" do
    def img(text) = html(text)[/<img[^>]*>/]

    it "renders a plain image with no size of its own" do
      expect(img("![Photo](/games/1.png)")).to include('src="/games/1.png"', 'alt="Photo"')
      expect(img("![Photo](/games/1.png)")).not_to include("style=")
    end

    it "caps the width with `|300`, never past the space it has" do
      out = img("![Photo|300](/games/1.png)")
      expect(out).to include('alt="Photo"', 'class="md-img"', "max-width: min(300px, 100%)")
      expect(out).not_to include("max-height")
    end

    it "caps both sides with `|300x200`, and takes a percentage width" do
      expect(img("![Photo|300x200](/a.png)")).to include("min(300px, 100%)", "max-height: 200px")
      expect(img("![Photo | 50%](/a.png)")).to include("max-width: min(50%, 100%)")
      expect(img("![Photo|x200](/a.png)")).to include("max-height: 200px")
      expect(img("![Photo|x200](/a.png)")).not_to include("max-width")
    end

    it "leaves an alt with a pipe but no size as written" do
      expect(img("![this|that](/a.png)")).to include('alt="this|that"')
      expect(img("![this|that](/a.png)")).not_to include("style=")
    end

    it "escapes the alt and source once, not twice" do
      out = img("![A & B|300](/a.png?x=1&y=2)")
      expect(out).to include('alt="A &amp; B"', 'src="/a.png?x=1&amp;y=2"')
      expect(out).not_to include("&amp;amp;")
    end

    it "centers an image on a `: … :` line" do
      out = html(": ![Photo|50%](/a.png) :")
      centered = %r{<div class="md-center"[^>]*><img [^>]*class="md-img"[^>]*></img></div>}
      expect(out).to match(centered)
    end

    it "keeps the size syntax out of every other kind of text" do
      expect(html('![Photo|300" onload="x](/a.png)')).not_to include("onload=\"")
    end
  end

  describe "paragraphs" do
    let(:glossary) {
      [
        "*Starter Deck:* _Has a name_",
        "",
        "*Tea Dragon:* _Has no cost._",
        "",
        "*Memory Card:* _Has a gradient._",
        "* _(Green: Spring)_",
        "",
        "*Market Card:* Bought from the market.",
        "  * Growth cards",
        "  * Item cards",
        "",
        "*Mentors Card:* A bonus",
        "  * Holder MUST use it",
      ].join("\n")
    }

    it "wraps every run of plain lines in its own paragraph, the first one included" do
      out = html(glossary)
      %w[Starter Tea Memory Market Mentors].each { |name|
        expect(out).to match(%r{<p><strong>#{name}[^<]*</strong>(?:(?!<p>).)*</p>})
      }
    end

    it "never puts a list inside a paragraph, or a line break beside one" do
      out = html(glossary)
      expect(out.scan("<ul>").size).to eq(3)
      expect(out).not_to match(%r{<p>(?:(?!</p>).)*<ul>}m)
      expect(out).not_to match(%r{<br>\s*<ul>|</ul>\s*<br>})
    end

    it "keeps a soft line break inside a paragraph" do
      expect(html("one\ntwo\n\nthree")).to include("<p>one<br>two</p><p>three</p>")
    end

    it "leaves a single run of plain text unwrapped" do
      expect(html("Buy milk")).to eq('<div class="markdown-container">Buy milk</div>')
      expect(html("one\ntwo")).to eq('<div class="markdown-container">one<br>two</div>')
    end

    it "never wraps a heading, rule or table in a paragraph" do
      out = html("# Title\n\nBody\n\n---\n\n| a | b |\n| 1 | 2 |\nAfter")
      expect(out).not_to match(%r{<p>\s*<(?:h1|hr|table)})
      expect(out).to include("<p>Body</p>", "<p>After</p>")
    end
  end

  describe "headings" do
    it "puts no line break between a heading and the line right under it" do
      expect(html("## Play\n* Draw a card\n* Buy one")).not_to match(%r{</h2>\s*<br})
      expect(html("## Play\nDraw a card")).not_to match(%r{</h2>\s*<br})
    end

    it "keeps a blank line under a heading when one was written" do
      expect(html("## Play\n\nDraw a card")).to match(%r{</h2>.*Draw a card}m)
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
      order = %r{<summary>Outer</summary>.*<summary>Inner</summary>.*B.*</details>.*C.*</details>}m
      expect(out).to match(order)
    end

    it "leaves an unclosed drawer, and one inside a code fence, as written" do
      expect(html("+++ Setup\nDeal.")).not_to include("<details")
      expect(html("```\n+++ Setup\nDeal.\n+++\n```")).not_to include("<details")
    end

    it "still finds a drawer after code that opens and closes on one line" do
      out = html("run ```ls``` first\n+++ Setup\nDeal.\n+++")
      expect(out).to include("<summary>Setup</summary>")
    end

    it "escapes html in the drawer the same as outside it" do
      out = html("+++ <b>x</b>\n<script>alert(1)</script>\n+++")
      expect(out).not_to include("<script>", "<b>")
    end

    it "adds no line breaks around the drawer" do
      out = html("Before\n+++ Setup\nDeal.\n+++\nAfter")
      expect(out).not_to match(%r{<br>\s*<details|</details>\s*<br>})
    end
  end
end
