RSpec.describe Arcana::Runes::Summons do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) {
    <<-ARCANA
      wa0d7 = Summons.create("Good morning! How was your sleep?", "", {
        t33bc = SummonsQuestion.scale("Sleep Quality", 0, 100, 50)::SummonsQuestion
        s5a6a = SummonsQuestion.scale("Sleep Length", 0, 100, 50)::SummonsQuestion
      }, false)::Summons
    ARCANA
  }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Summons]
  #   #find(String|Numeric)
  #   #all("complete?" Boolean(false))::Array
  #   #create("Title" TAB String BR "Params" TAB Hash? BR "Data" TAB Hash? BR "Questions" content(SummonsQuestion))
  #   .update("Title" TAB String BR "Params" TAB Hash? BR "Data" TAB Hash? BR "Questions" content(SummonsQuestion))::Boolean
  #   .destroy::Boolean
  #   .deliver::Boolean
  # [SummonsQuestion]
  #   #text(String:"Question Text" BR "Default" String)
  #   #checkbox(String:"Question Text" BR "Default" Boolean)
  #   #choices(String:"Question Text" content(String))
  #   #scale(String:"Question Text" BR Numeric?:"Min" Numeric?:"Max" Numeric?:"Default")

  describe "#create" do
    it "creates a SummonsQuestion" do
      expect_successful_arcana
      summons = Summons.last
      expect(ctx.dig(:vars, :t33bc)).to match_hash({
        class: :SummonsQuestion,
        value: {
          type:     :scale,
          question: "Sleep Quality",
          min:      0,
          max:      100,
          default:  50,
        },
      })
      found = ctx.dig(:vars, :wa0d7, :value)
      expect(found).to be_a(::Summons)
      expect(found.id).to eq(summons.id)
      expect(found.question).to eq("Good morning! How was your sleep?")
      expect(found.params).to be_nil
      expect(found.options).to eq([
        { "type" => "scale", "question" => "Sleep Quality", "min" => 0, "max" => 100, "default" => 50 },
        { "type" => "scale", "question" => "Sleep Length", "min" => 0, "max" => 100, "default" => 50 },
      ])
      expect(found.response).to be_nil
      expect(ctx[:output]).to eq([])
    end
  end

  # The Familiar thread is where a summons is answered, unless the summons says it
  # stays on /summons.
  describe "#create in the Familiar thread" do
    let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }
    let(:data) { %(Hash.keyval("action_event_id", 7)::Hash) }
    let(:code) {
      <<-ARCANA
        params = #{data}
        p = Summons.create("How was your shower, sir?", params, {
          q = SummonsQuestion.text("Notes", "")::SummonsQuestion
        }, true)::Summons
      ARCANA
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow_any_instance_of(described_class).to receive(:broadcast_push)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def forms
      ConversationAction.where(conversation: conversation, talent_name: Familiar::FormAction::TALENT_NAME)
    end

    it "posts it as a form, which pushes instead of the /summons link" do
      expect_any_instance_of(described_class).not_to receive(:broadcast_push)
      expect_successful_arcana

      expect(forms.map { |a| a.talent_input.dig("payload", "id") }).to eq([Summons.last.id])
      expect(WebPushNotifications).to have_received(:send_to_familiar)
    end

    context "when it is kept in the app" do
      let(:data) {
        <<~ARCANA.strip
          Hash.new({
              k1 = Keyval.new("action_event_id", 7)::Keyval
              k2 = Keyval.new("app_only", true)::Keyval
            })::Hash
        ARCANA
      }

      it "stays out of the thread and pushes the /summons link" do
        expect_any_instance_of(described_class).to receive(:broadcast_push)
        expect_successful_arcana

        expect(forms).to be_empty
        expect(WebPushNotifications).not_to have_received(:send_to_familiar)
      end
    end
  end

  describe "#deliver" do
    let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }
    let(:code) {
      <<-ARCANA
        asks = Summons.all(false)::Array
        open = asks.first()::Summons
        again = open.deliver()::Boolean
      ARCANA
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def forms
      ConversationAction.where(conversation: conversation, talent_name: Familiar::FormAction::TALENT_NAME)
    end

    it "asks again in the thread, in place of the form already there" do
      summons = user.summonses.create!(question: "Sick check-in", options: [{ type: :text, question: "Notes" }])
      Familiar::SummonsDelivery.post!(user, summons)
      first = forms.sole

      expect_successful_arcana
      expect(ctx.dig(:vars, :again, :value)).to be(true)
      expect(forms.where.not(id: first.id).sole.talent_input.dig("payload", "id")).to eq(summons.id)
      expect(first.reload).not_to be_pending
    end

    context "when it was already answered" do
      let(:answered) {
        user.summonses.create!(
          question: "Sick check-in",
          options:  [{ type: :text, question: "Notes" }],
          response: { "Notes" => "fine" },
        )
      }
      let(:code) {
        <<-ARCANA
          open = Summons.find(#{answered.id})::Summons
          again = open.deliver()::Boolean
        ARCANA
      }

      it "does nothing" do
        expect_successful_arcana
        expect(ctx.dig(:vars, :again, :value)).to be(false)
        expect(forms).to be_empty
      end
    end
  end

  describe "#chips" do
    let(:code) {
      <<-ARCANA
        colors = Hash.new({
          yesColor = Keyval.new("Yes", "#16A34A")::Keyval
          badColor = Keyval.new("No", "red")::Keyval
        })::Hash
        q = SummonsQuestion.chips("Washed it?", {
          a = String.new("Yes")::String
          b = String.new("No")::String
          c = String.new("Rockster160")::String
        }, "Yes", colors)::SummonsQuestion
      ARCANA
    }

    it "carries a color for each chip that has one" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to eq(
        type:     :chips,
        question: "Washed it?",
        choices:  ["Yes", "No", "Rockster160"],
        default:  "Yes",
        colors:   { "Yes" => "#16A34A", "Rockster160" => "#0160FF" },
      )
    end
  end

  describe "#chips that can go unanswered" do
    let(:code) {
      <<-ARCANA
        noColors = Hash.new({})::Hash
        q = SummonsQuestion.chips("Container", {
          a = String.new("Small Cosco Bin")::String
          b = String.new("Small Clear Container")::String
        }, "", noColors, true)::SummonsQuestion
      ARCANA
    }

    it "is marked optional and passes validation" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to include(
        type: :chips, choices: ["Small Cosco Bin", "Small Clear Container"], optional: true,
      )
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end
  end

  describe "#choices" do
    let(:code) {
      <<-ARCANA
        picked = Array.new({
          p1 = String.new("C?")::String
        })::Array
        q = SummonsQuestion.choices("actions", {
          a = String.new("C?")::String
          b = String.new("X C?")::String
        }, picked)::SummonsQuestion
        bare = SummonsQuestion.choices("actions", {
          c = String.new("C?")::String
        })::SummonsQuestion
      ARCANA
    }

    it "starts with the given choices ticked, and none when it's given none", :aggregate_failures do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to include(
        choices:  ["C?", "X C?"],
        selected: ["C?"],
      )
      expect(ctx.dig(:vars, :bare, :value).to_h.symbolize_keys[:selected]).to eq([])
    end
  end

  describe "#select" do
    let(:code) {
      <<-ARCANA
        names = Array.new({
          n1 = String.new("Forest Green")::String
          n2 = String.new("Red")::String
        })::Array
        q = SummonsQuestion.select("Filament", {
          list = Universal.ref(names)::Array
        }, "Red")::SummonsQuestion
      ARCANA
    }

    it "offers a list built ahead of time as the choices themselves" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to include(
        choices: ["Forest Green", "Red"],
        default: "Red",
      )
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end
  end

  describe "#search" do
    let(:code) {
      <<-ARCANA
        q = SummonsQuestion.search("Which print?", "action_events:print", "{notes}", "{timestamp}", true, false)::SummonsQuestion
        b = SummonsQuestion.search("Which?", "contacts:")::SummonsQuestion
      ARCANA
    }

    it "carries its search, its templates, and how many it answers with" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to eq(
        type:     :search,
        question: "Which print?",
        query:    "action_events:print",
        title:    "{notes}",
        detail:   "{timestamp}",
        multiple: true,
      )
      expect(ctx.dig(:vars, :b, :value).to_h.symbolize_keys).to eq(
        type: :search, question: "Which?", query: "contacts:",
      )
    end

    it "passes validation" do
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end
  end

  describe "#search with a default" do
    let!(:yoga) { FactoryBot.create(:box, user: user, name: "Yoga Room") }
    let(:code) {
      <<-ARCANA
        room = Box.find("#{yoga.param_key}")::Box
        q = SummonsQuestion.search("Location", "boxes:", "", "", false, false, room)::SummonsQuestion
      ARCANA
    }

    it "opens holding the box it was given" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :q, :value).to_h.symbolize_keys).to include(
        type: :search, query: "boxes:", default: { id: yoga.param_key, title: "Yoga Room" },
      )
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end
  end

  describe "#hint" do
    let(:code) {
      <<-ARCANA
        p = Summons.create("How many calories was toast?", "", {
          c = SummonsQuestion.text("Calories", "170")::SummonsQuestion
          h = SummonsQuestion.hint("Two slices white toast - 170")::SummonsQuestion
        }, false)::Summons
      ARCANA
    }

    it "sits in the question list as text with no default to post" do
      expect_successful_arcana
      expect(Summons.last.options.last).to eq({ "type" => "hint", "question" => "Two slices white toast - 170" })
    end
  end

  describe "#beside" do
    let(:code) {
      <<-ARCANA
        p = Summons.create("Calories for what you ate", "", {
          c = SummonsQuestion.number("Calories 1", 120, 0, 10000, 1)::SummonsQuestion
          box = SummonsQuestion.checkbox("Add 1", false)::SummonsQuestion
          a = SummonsQuestion.beside(box, "Add to Meal Builder")::SummonsQuestion
        }, false)::Summons
      ARCANA
    }

    it "puts the question on the line before it, under its own words" do
      expect_successful_arcana
      expect(Summons.last.options.last).to eq(
        "type"     => "checkbox",
        "question" => "Add 1",
        "default"  => false,
        "inline"   => true,
        "label"    => "Add to Meal Builder",
      )
      expect { Arcana::Validator.validate!(code) }.not_to raise_error
    end

    it "reaches the thread's form as an inline field still keyed by its question" do
      expect_successful_arcana
      field = Familiar::SummonsForm.new(Summons.last).form_fields.last

      expect(field).to include(key: "Add 1", label: "Add to Meal Builder", inline: true)
      expect(Familiar::FormFields.normalize([field]).sole).to include(key: "Add 1", inline: true)
    end
  end

  describe "a check-in's questions" do
    let(:code) {
      <<~'ARCANA'
        flagColors = Hash.new({
          flagRed = Keyval.new("🩸 Period", "#e5484d")::Keyval
        })::Hash
        flags = SummonsQuestion.toggles("Something happened", {
          flagOne = String.new("🩸 Period")::String
          flagTwo = String.new("💥 Meltdown")::String
        }, flagColors)::SummonsQuestion
        flagLabels = Hash.new({
          labelRabbit = Keyval.new("🩸 Period", "🐇")::Keyval
        })::Hash
        labeled = SummonsQuestion.toggles("Something happened", {
          labelOne = String.new("🩸 Period")::String
          labelTwo = String.new("💥 Meltdown")::String
        }, flagColors, flagLabels)::SummonsQuestion
        moved = SummonsQuestion.scale("Feeling", 0, 10, 6, true)::SummonsQuestion
      ARCANA
    }

    it "shows a toggle as its label while answering with its choice" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :flags, :value).symbolize_keys).not_to have_key(:labels)
      expect(ctx.dig(:vars, :labeled, :value).symbolize_keys).to include(
        choices: ["🩸 Period", "💥 Meltdown"],
        labels:  { "🩸 Period" => "🐇" },
      )
    end

    it "asks flags as toggles, answered like choices, and a slider only if moved" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :flags, :value)).to match_hash({
        type:     :choices,
        style:    :toggles,
        question: "Something happened",
        selected: [],
        choices:  ["🩸 Period", "💥 Meltdown"],
        colors:   { "🩸 Period" => "#e5484d" },
      })
      expect(ctx.dig(:vars, :moved, :value).symbolize_keys).to include(type: :scale, default: 6, optional: true)
    end
  end
end
