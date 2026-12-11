require "rails_helper"

# Not everyone in the household uses the whole app. Eve has no chores, no
# completions, and no pebbles, and no business firing commands at the owner's
# Mac. Before this, her companion was offered every talent regardless, and the
# Rules of the House taught chore-matching to every pet — so she'd have got
# something that kept reaching for a feature she doesn't have.
#
# Features are an ALLOW-list: a person holds a set, and anything outside it is
# unavailable. New PEOPLE get the default set at creation, so the fail-closed
# part lands on new FEATURES rather than on new accounts.
RSpec.describe Familiar::Features do
  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar) }

  def revoke!(*features)
    user.revoke_familiar_features!(*features)
    user.reload
  end

  def grant!(*features)
    user.grant_familiar_features!(*features)
    user.reload
  end

  describe "which talents the model is even shown" do
    def offered
      Familiar::Talents.function_schemas(user: user).pluck(:name)
    end

    it "offers the default set to a new account, which is everything but the Mac" do
      expect(offered).to include(:complete_chore, :withdraw_pebbles, :log_event, :add_list_item)
      # Driving the owner's machine is his to hand out, not a starting condition.
      expect(offered).not_to include(:mac_command)
    end

    # Granting it is no longer enough, and that is the point of OWNER_ONLY
    # being enforced rather than merely withheld from DEFAULT: `mac`,
    # `deliveries` and `job_search` are subtracted from anybody who isn't the
    # owner, so a stray grant - a script, a console, a hand-edited array - is
    # inert instead of a hole.
    it "refuses the Mac talent to anyone but the owner, granted or not" do
      grant!(:mac)

      expect(offered).not_to include(:mac_command)

      owner = User.me
      owner.grant_familiar_features!(:mac)

      expect(Familiar::Talents.function_schemas(user: owner.reload).pluck(:name)).to include(:mac_command)
    end

    it "drops a revoked feature's talents and leaves the rest alone" do
      revoke!(:chores)

      expect(offered).not_to include(
        :complete_chore, :create_chore, :edit_chore, :edit_chore_completion,
        :remove_chore_completion, :chore_progress, :withdraw_pebbles
      )
      expect(offered).to include(:log_event, :add_list_item, :set_timer, :add_agenda_item)
    end

    # The things that make a companion a companion rather than a front-end for
    # one subsystem. There's no way to withhold these.
    it "keeps core talents even for someone holding nothing at all" do
      user.update!(familiar_features: [])

      expect(offered).to include(:set_timer, :remind_when, :dispel, :check_weather, :run_ritual)
    end

    # A system caller isn't a person to restrict — treating nil as "holds
    # nothing" would quietly strip every talent off the eval harness. The hearth
    # talents are the exception: they need a hearth's thread, not a person.
    it "gates nothing when there's no user to check" do
      off_hearth = Familiar::Talents.all.reject { |talent| Familiar::Talents.hearth?(talent) || Familiar::Talents.internal?(talent) }

      expect(Familiar::Talents.function_schemas.length).to eq(off_hearth.length)
    end
  end

  # The reason for inverting: a capability added later reaches nobody until
  # someone decides it should, rather than reaching everyone before anyone
  # considered whether it should.
  describe "a feature nobody has been granted yet" do
    before { stub_const("#{described_class}::SECTIONS", described_class::SECTIONS.merge(images: %i[recent_images])) }

    it "is off and hides its context sections until it's granted" do
      expect(described_class.enabled?(user, :images)).to be(false)
      expect(described_class.missing_for(user)).to include(:images)
      expect(described_class.hidden_sections(user)).to include(:recent_images)

      grant!(:images)

      expect(described_class.hidden_sections(user)).not_to include(:recent_images)
    end
  end

  describe "what get_context will return" do
    it "drops a missing feature's sections rather than returning them empty" do
      revoke!(:chores)

      context = Familiar::Context.build(user, convo)

      # An empty chores_pending_today would read as "nothing due today", which
      # is a different statement from "chores aren't part of your setup".
      expect(context).not_to have_key(:chores_pending_today)
      expect(context).not_to have_key(:chores_all)
      expect(context).not_to have_key(:pebble_balance)
      expect(context).to have_key(:lists)
    end

    it "leaves a missing section out of the talent's own enum" do
      revoke!(:chores)

      enum = Familiar::Oracle::ContextTalent.schema(user: user).dig(:parameters, :properties, :sections, :items, :enum)

      expect(enum).not_to include(:chores_all, :pebble_balance)
      expect(enum).to include(:lists, :today_agenda)
    end

    it "refuses a missing section even when it's asked for by name" do
      revoke!(:chores)

      result = JSON.parse(Familiar::Oracle::ContextTalent.new(user, convo).call("sections" => ["chores_all"]))

      expect(result).not_to have_key("chores_all")
    end
  end

  # The schema was never offered, so reaching either of these means the model
  # invented the name — or a saved ritual outlived the feature it was built on.
  describe "a talent they don't hold, called anyway" do
    it "fails to resolve instead of running" do
      output = Familiar::Oracle::Turn.resolve_talent(
        Familiar::Talents[:mac_command],
        { name: :mac_command, arguments: { "command" => "dark_monitors" } },
        user: user, conversation: convo,
      )

      expect(output[:status]).to eq("failed")
    end

    it "is dropped by the builder the same way an unknown talent is" do
      revoke!(:chores)
      message = convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "…")

      result = Familiar::ProposalBuilder.create(
        user:    user,
        message: message,
        markers: [{ talent_name: :complete_chore, payload: { chore: "dishes" } }],
      )

      expect(result[:action]).to be_nil
      expect(result[:auto_ran]).to be(false)
    end
  end

  # Eve is IN the chore household - chores get attributed to her - so her
  # context would otherwise carry the whole household's roster. A core talent with
  # an option that reaches into chores is the same leak by a side door:
  # remind_when's chore condition would ping her when someone ELSE finished one.
  describe "a core talent with an option that reaches into a feature" do
    let(:talent) { Familiar::Talents[:remind_when] }

    def conditions
      Familiar::Talents.function_schemas(user: user)
        .find { |s| s[:name] == :remind_when }
        .dig(:parameters, :properties, :when, :enum)
    end

    it "keeps the talent but trims the option out of its enum" do
      revoke!(:chores)

      expect(Familiar::Talents.function_schemas(user: user).pluck(:name)).to include(:remind_when)
      expect(conditions).not_to include(:chore)
      expect(conditions).to include(:arrive, :depart, :deploy, :event, :agenda)
    end

    it "leaves every option for someone holding them all and trims each independently" do
      expect(conditions).to include(:arrive, :depart, :chore, :event, :agenda, :deploy)

      revoke!(:events, :agenda)

      expect(conditions).not_to include(:event, :agenda)
      expect(conditions).to include(:chore, :arrive)
    end

    it "refuses the option server-side when the model asks for it anyway" do
      revoke!(:chores)

      output = Familiar::Oracle::Turn.resolve_talent(
        talent,
        { name: :remind_when, arguments: { "text" => "floss", "when" => "chore", "target" => "Brush Teeth" } },
        user: user, conversation: convo,
      )

      expect(output[:status]).to eq("failed")
    end

    it "drops the marker at the builder too" do
      revoke!(:chores)
      message = convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "…")

      result = Familiar::ProposalBuilder.create(
        user:    user,
        message: message,
        markers: [{ talent_name: :remind_when, payload: { text: "floss", when: "chore", target: "Brush Teeth" } }],
      )

      expect(result[:action]).to be_nil
    end
  end

  # The briefing is chore-led by design - pending chores ARE the answer to
  # "what's on today". Pointed at someone without them, that guidance names
  # sections that aren't in their context at all.
  describe "the daily briefing" do
    # The whole day is worked out before the model sees it (Familiar::BriefingFacts)
    # and only the rules whose subject is on that day are carried, so chore
    # guidance needs chores in front of it, not just the feature switched on.
    def seed_with(facts)
      allow(Familiar::BriefingFacts).to receive(:build).and_return(
        { name: "Rocco", today: [], due: [], jobs: [], week: [], stash: [], weather: {}, alpine: {} }.merge(facts),
      )
      Familiar::TodayBriefing.send(:seed, user)
    end

    it "carries the day's jobs into the seed" do
      seed = seed_with(jobs: [{ id: 1, name: "Refill Kitty Food" }])

      expect(seed).to include("JOBS TODAY", "Refill Kitty Food")
    end

    # Someone without the feature has no chores to be due, so the section and
    # its rule are absent for exactly the same reason - one gate, not two.
    it "leaves the jobs section out on a day with none, including for someone without chores" do
      expect(seed_with({})).not_to include("JOBS TODAY")

      revoke!(:chores)
      expect(seed_with({})).not_to include("JOBS TODAY")
    end
  end

  describe "what the prompt says about it" do
    it "carries the missing features into the prompt" do
      revoke!(:chores)

      prompt = Familiar::Personality.for(user, conversation: convo)

      expect(prompt).to include("What this person doesn't have")
    end

    # The owner, because they're the only one who CAN hold everything now -
    # anybody else is missing the three that are his by definition, and the
    # block correctly says so.
    it "says nothing at all for someone holding everything" do
      owner = User.me
      owner.grant_familiar_features!(*described_class.all)
      owner_convo = owner.conversations.create!(mode: :familiar)

      prompt = Familiar::Personality.for(owner.reload, conversation: owner_convo)
      expect(prompt).not_to include("What this person doesn't have")
    end

    it "tells everyone else the owner's are not theirs" do
      grant!(*described_class.all)

      # Named off OWNER_ONLY rather than listed out, so the next one added to it
      # is covered on the day it lands instead of failing this and being pasted
      # into the expectation.
      expect(described_class.missing_for(user)).to contain_exactly(*described_class::OWNER_ONLY)
    end
  end

  describe "storing it" do
    it "is a data change, not a branch keyed on who someone is" do
      revoke!(:chores)
      expect(user.familiar_feature?(:chores)).to be(false)
      expect(user.familiar_feature?(:lists)).to be(true)

      grant!(:chores)
      expect(user.familiar_feature?(:chores)).to be(true)
    end

    it "hands a brand-new account the default set rather than nothing" do
      expect(create(:user).familiar_features).to match_array(described_class::DEFAULT.map(&:to_s))
    end

    it "ignores a name that isn't a real feature rather than half-granting something" do
      user.update!(familiar_features: ["nonsense"])

      expect(described_class.enabled_for(user.reload)).to be_empty
    end

    it "doesn't double up when the same feature is granted twice" do
      user.update!(familiar_features: [])
      grant!(:chores)
      grant!(:chores)

      expect(user.reload.familiar_features).to eq(["chores"])
    end
  end

  # Every talent has to land in a feature, or withholding one would quietly leave
  # a way back into it.
  it "accounts for every registered talent" do
    known   = described_class.all + [described_class::CORE]
    strays  = Familiar::Talents.all.reject { |talent| known.include?(talent[:feature]) }

    expect(strays.map { |t| [t[:name], t[:feature]] }).to be_empty
  end
end
