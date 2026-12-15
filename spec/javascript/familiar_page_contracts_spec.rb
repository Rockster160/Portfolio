require "rails_helper"

# Names the Familiar page's JavaScript shares with its markup, its stylesheet
# and the server. Nothing links the two ends of each, so a rename on one side
# fails silently on the other; these read the files and check they still agree.
RSpec.describe "Familiar page contracts" do
  let(:familiar_js) { Rails.root.join("app/javascript/src/pages/familiar") }
  let(:index_js) { familiar_js.join("index.js").read }
  let(:show_erb) { Rails.root.join("app/views/familiar/show.html.erb").read }

  # A ConversationAction only shows if the client mounts something under it: a
  # `talent_name ===` branch in the renderer or a name on BUTTON_TALENTS.
  # Otherwise the message renders with its buttons dropped.
  describe "message actions" do
    it "mounts something for every action the server attaches" do
      attached = [
        "familiar_proposals",
        "familiar_relay_answer",
        Familiar::ReminderList::TALENT_NAME,
        Familiar::FormAction::TALENT_NAME,
        Familiar::TimerCycle::TALENT_NAME,
        Familiar::FeatureRequests::TALENT_NAME,
      ]
      button_talents = index_js[/BUTTON_TALENTS = \[([^\]]*)\]/, 1].to_s
      missing = attached.reject { |name|
        index_js.include?(%(talent_name === "#{name}")) || button_talents.include?(%("#{name}"))
      }

      expect(missing).to be_empty, "the client mounts nothing for #{missing.inspect}"
    end
  end

  # The auto-reload holds off while anything is open over the thread, found by
  # selector. One that stops matching reloads the page out from under an open
  # drawer or a half-edited reminder.
  describe "surfaces that hold off the idle reload" do
    let(:block) { index_js[/const OVERLAYS = \[(.*?)\];/m, 1].to_s }
    let(:selectors) { block.scan(/"([^"]+)"/).flatten }

    it "names something that still exists, for every one of them" do
      # Every Familiar module plus the shell, less the list itself, so the list
      # can't satisfy the check by quoting itself.
      sources = Dir[familiar_js.join("**/*.js").to_s].map { |path| File.read(path) }
      haystack = sources.join("\n").sub(block, "") + show_erb

      expect(selectors).to include("dialog[open]", ".familiar-drawer.open")
      selectors.each do |selector|
        base   = selector.sub(/:not\(.+\)\z/, "").sub(/\[open\]\z/, "")
        needle = base.delete_prefix(".").delete_prefix("[").delete_suffix("]").split(".").first
        expect(haystack).to include(needle), "#{selector} matches nothing in Familiar any more"
      end
    end

    # The drawer's open state is a plain class rather than an attribute the
    # browser keeps, so it's the one that can drift from its selector.
    it "opens the drawer with the class the selector looks for" do
      expect(familiar_js.join("conversations.js").read).to include('drawer.classList.add("open")')
    end
  end

  # The reminder editor paints one modal for every kind of row, and each paint
  # function only sets what applies, so `resetFields` has to know every field or
  # one row's value shows up under the next.
  describe "the reminder editor" do
    let(:reminders_js) { familiar_js.join("reminders.js").read }

    # Painted on every open, or structural (a button, a static label), so they
    # can't carry a stale value between rows. Plus the selects paintRepeat and
    # paintMonthly set whenever their block is visible, and which are read back
    # only when that block applies.
    let(:safe_to_skip) {
      %w[title preview-title preview-body summary when-label cancel save freq unit monthmode setpos]
    }

    let(:declared_fields) {
      from = show_erb.index("data-familiar-reminder-edit")
      to = show_erb.index("data-familiar-settings-modal")
      show_erb[from...to].scan(/data-familiar-edit-([a-z-]+)/).flatten.uniq.sort
    }

    let(:reset_fields) {
      %w[VALUE_FIELDS TOGGLE_FIELDS].flat_map { |constant|
        reminders_js[/#{constant} = \[(.*?)\]/m, 1].to_s.scan(/"([a-z-]+)"/).flatten
      }
    }

    it "clears or deliberately skips every field in the editor, and only fields it has" do
      missing = declared_fields - reset_fields - safe_to_skip
      stale = reset_fields - declared_fields

      expect(missing).to be_empty,
        "add these to VALUE_FIELDS / TOGGLE_FIELDS in reminders.js: #{missing.join(", ")}"
      expect(stale).to be_empty, "reminders.js resets fields that aren't there: #{stale.join(", ")}"
    end

    # An author `display` beats the `hidden` attribute's UA rule, so a flex
    # container stays on screen when the editor hides it unless it says otherwise.
    it "guards each toggled container against the display/hidden trap" do
      css = Rails.root.join("app/assets/stylesheets/pages/familiar.scss").read

      toggled = %w[familiar-edit-row familiar-edit-repeat familiar-edit-days familiar-modal-label]
      toggled.each do |klass|
        guarded = css.include?(".#{klass}[hidden]") || rule_block(css, klass).include?("&[hidden]")

        expect(guarded).to be(true), ".#{klass} sets a display, so `hidden` won't hide it"
      end
    end

    # The class's own declarations, brace-matched: a plain regex runs past the
    # closing brace and finds an `&[hidden]` belonging to something else.
    def rule_block(css, klass)
      start = css.index(/^\.#{Regexp.escape(klass)}\s*\{/)
      return "" if start.nil?

      depth = 0
      css[start..].each_char.with_index do |char, offset|
        depth += 1 if char == "{"
        next unless char == "}"

        depth -= 1
        return css[start, offset + 1] if depth.zero?
      end
      ""
    end
  end
end
