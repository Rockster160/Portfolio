require "rails_helper"

# Familiar filling out the app's own Summons surveys on the person's behalf. The
# archetypes are real shapes, because the feature turns on telling a load-time
# DEFAULT apart from an ANSWER.
RSpec.describe "Familiar summons talents" do
  let(:user) { create(:user) }

  def make_summons(question:, options:, params: {})
    Summons.create!(user: user, question: question, options: options, params: params, answer_type: :single)
  end

  # "How many calories was cafe protein shake?" - Notes arrives filled from the
  # item name, Calories is the one thing Familiar has to get from the person.
  def calorie_summons
    make_summons(question: "How many calories was cafe protein shake?", options: [
      { "type" => "text", "default" => "cafe protein shake", "question" => "Notes" },
      { "type" => "text", "default" => "", "question" => "Calories" },
    ])
  end

  # "Good morning! How was your sleep?" - seven 0-100 scales that all default to
  # 0. Submitting those defaults logs the worst possible night, which is the
  # single most damaging thing this feature could do.
  def morning_summons
    scales = ["Sleep Quality", "Sleep Length", "Sleepy | Alert", "Stress | Relaxed"]
    make_summons(question: "Good morning! How was your sleep?", options: scales.map { |q|
      { "max" => 100, "min" => 0, "type" => "scale", "default" => 0, "question" => q }
    })
  end

  # "Who did: Puppy Up?" - a select with no default next to a datetime that
  # loads with now. One gap, one field already answered.
  def chore_summons
    make_summons(question: "Who did: Puppy Up?", options: [
      { "type" => "select", "choices" => %w[Rockster160 Alchemibluum Eve], "default" => "", "question" => "Who did it?" },
      { "type" => "datetime", "default" => "2026-07-29T13:52", "question" => "When?" },
    ])
  end

  # "How was your shower, sir?" - the Duration field does not exist on the row.
  # Spell 232 computes it and pushes it on at load, so a Familiar that reads
  # `options` directly cannot see it and a Familiar that hydrates can.
  def shower_summons
    make_summons(question: "How was your shower, sir?", options: [
      { "type" => "choices", "choices" => ["Washed Hair", "Washed Body", "Shaved Face"], "question" => "actions", "selected" => [] },
      { "type" => "text", "default" => "", "question" => "With" },
    ])
  end

  def hydrates_shower!
    allow(::Arcana).to receive(:invoke) { |_u, scope, record|
      next true unless scope == :summons && record.is_a?(Summons) && record[:state].to_s == "load"

      record.update!(options: record.options + [
        { "max" => nil, "min" => nil, "step" => nil, "type" => "number", "default" => 29, "question" => "Duration" },
      ])
      true
    }
  end

  def form_for(summons)
    Familiar::SummonsForm.hydrate(summons, user: user)
  end

  def run(talent_name, payload)
    talent  = Familiar::Talents[talent_name]
    confirm = talent[:confirm].call(payload, Familiar::TalentContext.new(user))
    talent[:execute].call(payload.merge(confirm[:resolved] || {}), Familiar::TalentContext.new(user))
  end

  before {
    allow(::Arcana).to receive(:invoke).and_return(true)
  }

  describe Familiar::SummonsForm do
    # A loaded value is the form's, not the person's, so it is marked to be
    # judged; what they already gave is theirs.
    it "treats a prefilled default as an answer, an empty one as a gap, and says whose each is", :aggregate_failures do
      summons = calorie_summons
      form = form_for(summons)

      expect(form.fields.pluck(:question)).to eq(["Notes", "Calories"])
      expect(form.fields.first).to include(question: "Notes", value: "cafe protein shake", from: :default)
      expect(form.fields.last).not_to have_key(:from)
      expect(form.needs_value).to eq(["Calories"])
      expect(form.defaulted).to eq(["Notes"])

      summons.update!(response: { "Calories" => "240" })
      form = form_for(summons)
      expect(form.fields.last).to include(question: "Calories", value: "240", from: :answer)
      expect(form.defaulted).to eq(["Notes"])
    end

    it "layers answers over the prefills, and refuses a question not on the form", :aggregate_failures do
      form     = form_for(calorie_summons)
      response = form.build_response({ "Calories" => "240" })

      expect(response).to eq("Notes" => "cafe protein shake", "Calories" => "240")
      expect(form.missing(response)).to be_empty
      expect { form.build_response({ "Protein" => "30" }) }.to raise_error(/Protein/)
    end

    # Submitting scale defaults would log the worst possible night.
    it "treats a scale on its own floor as unanswered, matches loosely, and keeps it in range", :aggregate_failures do
      form = form_for(morning_summons)

      expect(form.needs_value).to contain_exactly("Sleep Quality", "Sleep Length", "Sleepy | Alert", "Stress | Relaxed")
      expect(form.fields.first).to include(type: :scale, min: 0, max: 100)
      # The question need not reproduce the punctuation.
      expect(form.build_response({ "sleepy alert" => 80 })["Sleepy | Alert"]).to eq("80")
      expect(form.missing(form.build_response({ "Sleep Quality" => 70 }))).to contain_exactly("Sleep Length", "Sleepy | Alert", "Stress | Relaxed")
      expect { form.build_response({ "Sleep Quality" => 400 }) }.to raise_error(RuntimeError)
    end

    it "reads the fields a load attunement adds, and falls back to the skeleton if hydration fails", :aggregate_failures do
      hydrates_shower!
      form = form_for(shower_summons)

      expect(form.fields.find { |f| f[:question] == "Duration" }[:value]).to eq(29)
      expect(form.needs_value).to match_array(%w[actions With])

      allow(::Arcana).to receive(:invoke).and_raise("arcana exploded")
      expect(form_for(calorie_summons).fields.pluck(:question)).to eq(["Notes", "Calories"])
    end

    # The spell that created the summons wrote the time; inviting a model to
    # "check" it gets it moved to now. Still overridable, just not offered up.
    it "keeps timestamps off the review list but takes an explicit one, and only valid choices", :aggregate_failures do
      form = form_for(chore_summons)

      expect(form.fields.last).to include(question: "When?", from: :default)
      expect(form.defaulted).to be_empty
      expect(form.build_response({ "Who did it?" => "Eve", "When?" => "2026-07-29 08:15" })["When?"]).to eq("2026-07-29T08:15")
      expect { form.build_response({ "Who did it?" => "Chelsea" }) }.to raise_error(RuntimeError)
      expect { form.build_response({ "Who did it?" => "rockster160" }) }.not_to raise_error
    end

    it "submits each type in the shape the form posts" do
      summons = make_summons(question: "How was it?", options: [
        { "type" => "datetime", "default" => "", "question" => "Timestamp" },
        { "type" => "choices", "choices" => %w[V O H], "question" => "actions", "selected" => [] },
        { "type" => "checkbox", "default" => "false", "question" => "Counted?" },
        { "type" => "textarea", "default" => "", "question" => "Comments" },
      ])
      response = form_for(summons).build_response({
        "Timestamp" => "2026-07-30 09:15",
        "actions"   => "v, h",
        "Counted?"  => "yep",
        "Comments"  => "  good one  ",
      })

      expect(response["Timestamp"]).to eq("2026-07-30T09:15")
      expect(response["actions"]).to eq(%w[V H])
      expect(response["Counted?"]).to eq("true")
      expect(response["Comments"]).to eq("good one")
    end

    # The page's colour picker holds only #rrggbb, so a filament's colour read
    # off a photo has to arrive as a hex, and a word is sent back to be fixed.
    it "submits a colour as #rrggbb and refuses one named in words", :aggregate_failures do
      summons = make_summons(question: "Add Filament", options: [
        { "type" => "color", "default" => "#000000", "question" => "Color" },
      ])
      form = form_for(summons)

      expect(form.build_response({ "Color" => "#1E5BD8" })["Color"]).to eq("#1e5bd8")
      expect(form.build_response({ "Color" => "1e5bd8" })["Color"]).to eq("#1e5bd8")
      expect(form.build_response({ "Color" => "#15d" })["Color"]).to eq("#1155dd")
      expect { form.build_response({ "Color" => "blue" }) }.to raise_error(/takes a colour as #rrggbb/)
    end

    it "renders every type the page draws as that same widget in the thread" do
      options = [
        { "type" => "text", "question" => "Notes", "default" => "fine" },
        { "type" => "duration", "question" => "Duration", "default" => "52" },
        { "type" => "textarea", "question" => "Comments", "default" => "" },
        { "type" => "number", "question" => "Reps", "default" => 10, "min" => 0, "max" => 50, "step" => 5 },
        { "type" => "scale", "question" => "Sleepy | Alert", "min" => 0, "max" => 100, "default" => 60 },
        { "type" => "checkbox", "question" => "Counted?", "default" => "true" },
        { "type" => "choices", "question" => "actions", "choices" => %w[V O H], "selected" => ["V"] },
        { "type" => "select", "question" => "Spool", "choices" => %w[Red Blue], "default" => "Blue" },
        { "type" => "chips", "question" => "Who?", "choices" => %w[A B], "default" => "A" },
        { "type" => "date", "question" => "Day", "default" => "2026-10-21" },
        { "type" => "datetime", "question" => "When?", "default" => "2026-10-21T09:15" },
        { "type" => "time", "question" => "At", "default" => "09:15" },
        { "type" => "color", "question" => "Color", "default" => "#4488ff" },
      ]
      fields = Familiar::FormFields.normalize(form_for(make_summons(question: "All of it", options: options)).form_fields)

      expect(fields.map { |f| [f[:key], f[:type]] }).to eq(options.map { |o| [o["question"], o["type"].to_sym] })
      expect(fields.find { |f| f[:key] == "Duration" }[:value]).to eq("52")
      expect(fields.find { |f| f[:key] == "Reps" }).to include(min: 0, max: 50, step: 5)
      expect(fields.find { |f| f[:key] == "actions" }[:value]).to eq(["V"])
    end

    it "submits a duration as typed, the way the page's box posts it" do
      summons = make_summons(question: "Shower", options: [{ "type" => "duration", "question" => "Duration", "default" => "" }])
      form = form_for(summons)
      collected, errors = Familiar::FormFields.collect(form.form_fields, { "Duration" => " 1h 32 " })

      expect([collected, errors]).to eq([{ "Duration" => "1h 32" }, []])
      expect(form.build_response(collected)).to eq("Duration" => "1h 32")
    end

    it "keeps hidden fields at their defaults, the way the form submits them" do
      summons = make_summons(question: "Dinner?", options: [
        { "question" => "What sounds good?", "type" => "text", "default" => "" },
        { "question" => "src", "type" => "hidden", "default" => "familiar" },
      ])
      form     = form_for(summons)
      response = form.build_response({ "What sounds good?" => "tacos" })

      expect(response).to eq("What sounds good?" => "tacos", "src" => "familiar")
      expect(form.needs_value).to eq(["What sounds good?"])
      expect(form.summary_lines(response)).to eq(["What sounds good?: tacos"])
    end

    it "carries a hint as small print on the field above it, never as a question" do
      summons = make_summons(question: "How many calories was Betos Burrito?", options: [
        { "question" => "Calories", "type" => "text", "default" => "850" },
        { "question" => "Full California burrito - 850", "type" => "hint" },
        { "question" => "Caffeine", "type" => "text", "default" => "" },
      ])
      form = form_for(summons)

      expect(form.fields.pluck(:question)).to eq(["Calories", "Caffeine"])
      expect(form.form_fields.first[:hint]).to eq("Full California burrito - 850")
      expect(form.form_fields.last).not_to have_key(:hint)
      expect(form.build_response({ "Caffeine" => "0" })).to eq("Calories" => "850", "Caffeine" => "0")
    end

    # A slider that waits on the last answer until it's touched: never
    # required, never an answer of its own, and left out when nobody moved it.
    it "leaves an untouched only-if-moved slider out of the response", :aggregate_failures do
      summons = make_summons(
        question: "Morning check-in",
        options:  [
          {
            type:     :choices,
            style:    :toggles,
            labels:   { "🩸 Period" => "🩸" },
            question: "Something happened",
            choices:  ["🩸 Period"],
            selected: [],
          },
          { type: :scale, question: "Feeling", min: 0, max: 10, default: 6, optional: true },
          { type: :scale, question: "Sound", min: 0, max: 10, default: 4, optional: true },
        ],
      )
      form = form_for(summons)

      feeling = form.form_fields.find { |field| field[:key] == "Feeling" }
      expect(feeling).to include(required: false, placeholder: 6)
      expect(feeling).not_to have_key(:value)
      expect(form.form_fields.first).to include(style: :toggles, labels: { "🩸 Period" => "🩸" })
      expect(form.needs_value).to eq(["Something happened"])

      response = form.build_response({ "Something happened" => [], "Feeling" => "6", "Sound" => "" })
      expect(response).to eq("Something happened" => [], "Feeling" => "6")
      expect(form.missing(response)).to be_empty
      expect(form.summary_lines(response)).to eq(["Something happened: ", "Feeling: 6"])
    end

    it "answers chips with the choice and shows its label" do
      summons = make_summons(question: "Who did: Dishes?", options: [
        {
          "type"     => "chips",
          "question" => "Who did it?",
          "choices"  => ["Rockster160", "Alchemibluum"],
          "labels"   => { "Rockster160" => "Me", "Alchemibluum" => "Chelsea" },
        },
      ])
      form = form_for(summons)

      expect(form.form_fields.first).to include(labels: { "Rockster160" => "Me", "Alchemibluum" => "Chelsea" })
      response = form.build_response({ "Who did it?" => "Alchemibluum" })
      expect(response).to eq("Who did it?" => "Alchemibluum")
      expect(form.summary_lines(response)).to eq(["Who did it?: Chelsea"])
    end

    it "lets an optional row of chips go unanswered" do
      summons = make_summons(question: "Add Box", options: [
        { "type" => "chips", "question" => "Container", "choices" => ["Small Cosco Bin"], "optional" => true },
        { "type" => "chips", "question" => "Who?", "choices" => %w[A B] },
      ])
      form = form_for(summons)

      expect(form.form_fields.pluck(:required)).to eq([false, true])
      expect(form.needs_value).to eq(["Who?"])
      expect(form.build_response({ "Container" => "", "Who?" => "A" })).to eq("Container" => "", "Who?" => "A")
    end

    it "reports a summons whose options are not a question list as unanswerable" do
      summons = make_summons(question: "Legacy", options: { "some" => "hash" })

      expect(form_for(summons).answerable?).to be(false)
    end
  end

  describe "read_summons" do
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

    def read(args)
      JSON.parse(Familiar::Oracle::SummonsTalent.new(user, convo).call(args))
    end

    # The computed Duration is exactly the kind of value that looks answered
    # and often isn't, so it comes back flagged for review.
    it "hands back the hydrated fields and names the gaps", :aggregate_failures do
      hydrates_shower!
      summons = shower_summons

      out = read({ "id" => summons.id })

      expect(out["id"]).to eq(summons.id)
      expect(out["title"]).to eq("How was your shower, sir?")
      expect(out["fields"].pluck("question")).to include("Duration")
      expect(out["needs_value"]).to contain_exactly("actions", "With")
      expect(out["defaulted"]).to eq(["Duration"])
    end

    it "picks the only pending summons with no id, and asks which when several are pending", :aggregate_failures do
      summons = calorie_summons
      expect(read({ "id" => nil })["id"]).to eq(summons.id)

      chore_summons
      out = read({ "id" => nil })
      expect(out["choose"].length).to eq(2)
      expect(out).not_to have_key("fields")
    end

    it "errors on an id that has already been answered" do
      summons = calorie_summons
      summons.update!(response: { "Calories" => "1" })

      expect(read({ "id" => summons.id })["error"]).to be_present
    end
  end

  describe "a search question" do
    let!(:dragon) { user.action_events.create!(name: "Print", notes: "Dragon", timestamp: 1.day.ago) }
    let!(:benchy) { user.action_events.create!(name: "Print", notes: "Benchy", timestamp: 1.hour.ago) }

    def search_summons(**extra)
      make_summons(question: "Printed", options: [
        { "type" => "search", "question" => "Which?", "query" => "action_events:print", "title" => "{notes}" }.merge(extra),
      ])
    end

    it "goes out as a search box holding its pick drawn as the dropdown draws it" do
      summons = search_summons
      summons.update!(response: nil)
      form  = form_for(summons)
      field = Familiar::FormFields.normalize(form.form_fields("Which?" => { "id" => dragon.id, "title" => "Dragon" })).first

      expect(field).to include(type: :search, search: include(query: "action_events:print", title: "{notes}"))
      expect(field[:value]).to include("id" => dragon.id, "title" => "Dragon", "html" => "Dragon")
    end

    it "submits what was picked in the thread, checked against the search" do
      form = form_for(search_summons)
      collected, errors = Familiar::FormFields.collect(form.form_fields, { "Which?" => { "id" => dragon.id.to_s, "title" => "x" } })

      expect(errors).to eq([])
      expect(form.build_response(collected)).to eq("Which?" => { "id" => dragon.id, "title" => "Dragon" })
    end

    it "takes the words Familiar heard and picks the best match" do
      summons = search_summons
      run(:answer_summons, { id: summons.id, answers: { "Which?" => "benchy" } })

      expect(summons.reload.response).to eq("Which?" => { "id" => benchy.id, "title" => "Benchy" })
    end

    it "shows the titles of what it is about to submit on the row" do
      summons = search_summons("multiple" => true)
      talent  = Familiar::Talents[:answer_summons]
      ctx     = Familiar::TalentContext.new(user)
      confirm = talent[:confirm].call({ id: summons.id, answers: { "Which?" => %w[benchy dragon] } }, ctx)

      expect(confirm[:resolved][:lines]).to eq(["Which?: Benchy, Dragon"])
    end
  end

  describe "answer_summons" do
    it "submits every field at once and invokes its completion" do
      summons = chore_summons

      run(:answer_summons, { id: summons.id, answers: { "Who did it?" => "Eve" } })

      expect(summons.reload.response).to eq("Who did it?" => "Eve", "When?" => "2026-07-29T13:52")
      expect(user.summonses.unanswered).to be_empty
      expect(::Arcana).to have_received(:invoke).with(user, :summons, anything).at_least(:once)
    end

    it "refuses to submit while a field is still empty" do
      summons = morning_summons
      talent  = Familiar::Talents[:answer_summons]

      expect {
        talent[:confirm].call({ id: summons.id, answers: { "Sleep Quality" => 70 } }, Familiar::TalentContext.new(user))
      }.to raise_error(RuntimeError)
      expect(summons.reload.response).to be_nil
    end

    it "shows every field it is about to submit on the row" do
      summons = calorie_summons
      talent  = Familiar::Talents[:answer_summons]
      ctx     = Familiar::TalentContext.new(user)
      confirm = talent[:confirm].call({ id: summons.id, answers: { "Calories" => "240" } }, ctx)
      label   = talent[:label].call({ id: summons.id }.merge(confirm[:resolved]), ctx)

      expect(label[:title]).to eq("How many calories was cafe protein shake?")
      expect(label[:sub]).to include("cafe protein shake", "240")
    end

    it "takes an answers object that arrived as a JSON string, and treats an empty one as missing", :aggregate_failures do
      summons = calorie_summons
      talent  = Familiar::Talents[:answer_summons]
      payload, errors = Familiar::Talents.validate_payload(talent, { id: summons.id, answers: '{"Calories":"240"}' })

      expect(errors).to be_empty
      expect(payload[:answers]).to eq("Calories" => "240")

      _payload, errors = Familiar::Talents.validate_payload(talent, { id: 1, answers: {} })
      expect(errors.join).to include("answers")
    end

    it "no-ops on a summons that got answered between the proposal and the tap" do
      summons = calorie_summons
      talent  = Familiar::Talents[:answer_summons]
      ctx     = Familiar::TalentContext.new(user)
      confirm = talent[:confirm].call({ id: summons.id, answers: { "Calories" => "240" } }, ctx)
      summons.update!(response: { "Calories" => "180" })

      result = talent[:execute].call({ id: summons.id }.merge(confirm[:resolved]), ctx)

      expect(result[:already]).to be(true)
      expect(summons.reload.response).to eq("Calories" => "180")
    end

    it "collapses two calls for the same summons into one row" do
      keys = [7, 7, 8].map { |id| Familiar::Talents[:answer_summons][:merge_key].call({ id: id }) }

      expect(keys.uniq.length).to eq(2)
    end

    it "drops strict mode on the schema, since the keys are the summons' own" do
      schema = Familiar::Talents.function_schema(Familiar::Talents[:answer_summons])

      expect(schema[:strict]).to be(false)
      expect(schema[:parameters][:properties][:answers]).to include(type: :object, additionalProperties: true)
    end
  end

  it "skip_summons destroys the summons and invokes the skip" do
    summons = calorie_summons

    run(:skip_summons, { id: summons.id })

    expect(Summons.find_by(id: summons.id)).to be_nil
    expect(::Arcana).to have_received(:invoke).with(user, :summons, anything)
  end

  it "lists pending summonses as an index, leaving the real fields to read_summons" do
    summons = calorie_summons

    listed = Familiar::Context.send(:pending_summonses, user)
    expect(listed).to include(hash_including(id: summons.id, title: summons.question))
    expect(listed.first[:questions]).to eq(["Notes", "Calories"])
  end

  # The whole loop, as Familiar actually runs it: read the form, fill it, speak.
  describe "over a full turn" do
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

    before {
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      convo.update_columns(familiar_theme: "byte")
    }

    def turn(rounds, text:)
      inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: text)
      Familiar::Oracle::Turn.run!(inbound, client: FakeFamiliarClient.new(rounds))
      convo.messages.where(direction: :inbound).order(:created_at).to_a
    end

    def form_message(messages)
      messages.find { |m| m.metadata["talent_name"] == Familiar::FormAction::TALENT_NAME }
    end

    it "reads the summons, then posts it as a filled-in form of its own" do
      summons = chore_summons

      messages = turn(
        [
          { tool_calls: [{ name: :read_summons, arguments: { "id" => summons.id } }] },
          { tool_calls: [{ name: :answer_summons, arguments: { "id" => summons.id, "answers" => { "Who did it?" => "Eve" } } }] },
          { text: "Eve took the puppy out - check it over and send it." },
        ],
        text: "eve did puppy up",
      )

      form = form_message(messages)
      values = form.metadata["form"]["fields"].to_h { |f| [f["key"], f["value"]] }
      expect(values["Who did it?"]).to eq("Eve")
      expect(values["When?"]).to eq("2026-07-29T13:52") # the timestamp it was told to leave alone
      expect(messages.first.body).to eq("Eve took the puppy out - check it over and send it.")
      expect(summons.reload.response).to be_nil # nothing is written until they send
    end

    # With an editable form in front of them, the gaps ARE the ask.
    it "posts the form with the gaps still blank rather than stopping to ask" do
      summons = morning_summons

      messages = turn(
        [
          { tool_calls: [{ name: :read_summons, arguments: { "id" => summons.id } }] },
          { tool_calls: [{ name: :answer_summons, arguments: { "id" => summons.id, "answers" => { "Sleep Quality" => 70 } } }] },
          { text: "Put you at a 70 for quality - drag the rest to wherever they landed." },
        ],
        text: "slept about a 70",
      )

      form = form_message(messages)
      values = form.metadata["form"]["fields"].to_h { |f| [f["key"], f["value"]] }
      expect(values["Sleep Quality"]).to eq("70")
      expect(values["Sleep Length"]).to be_blank
      expect(summons.reload.response).to be_nil
    end

    it "does not retract the reply just because nothing is on a checklist" do
      # A posted form is a pending row in every sense that matters: it's visible
      # and it's waiting on them, so saying so isn't an unbacked claim.
      summons = chore_summons

      messages = turn(
        [
          { tool_calls: [{ name: :answer_summons, arguments: { "id" => summons.id, "answers" => { "Who did it?" => "Eve" } } }] },
          { text: "That's set to log - send it when it looks right." },
        ],
        text: "eve did puppy up",
      )

      expect(messages.first.body).to eq("That's set to log - send it when it looks right.")
      expect(form_message(messages)).to be_present
    end
  end
end
