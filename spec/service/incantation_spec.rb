RSpec.describe Incantation do
  include ActiveJob::TestHelper

  def speak(msg, user=@user)
    res = Incantation.speak(user, msg)
    Array.wrap(res)[0]
  end

  before do
    # These are built once in before(:context) and shared by every example, so
    # their association caches outlive the per-example transaction that rolled
    # the rows back. `pluck` reads a loaded relation straight from that cache,
    # which handed later examples either rows that no longer exist or an empty
    # set that does. Reload drops the caches so each example queries for real.
    [@admin, @default_list, @other_list].compact.each(&:reload)
    Time.zone = User.timezone
    Timecop.freeze(Time.zone.local(2022, 6, 24, 5, 45))
  end

  after do
    Timecop.return
    # `Time.zone=` is a thread-local that outlives the example. Leaving it set
    # meant every file that ran after this one in the same process built its
    # times in Denver instead of the app default, which quietly moved dates
    # across midnight in specs that had nothing to do with Incantation.
    Time.zone = Rails.application.config.time_zone
  end

  before(:context) do
    @admin = User.me
    @admin.contacts.create(JSON.parse(File.read("address_book.json"), symbolize_names: true))
    contact_id = @admin.contacts.find_by(name: "Brendan").id
    mom_id = @admin.contacts.find_by(name: "Mom").id
    @admin.crystals.dig_set(:oauth, :venmo_api, :contact_ids, contact_id.to_s, "brendanvenmoid")
    @admin.crystals.dig_set(:oauth, :venmo_api, :contact_ids, mom_id.to_s, "momvenmoid")
    @default_list = @admin.lists.find_or_create_by(name: "TODO")
    @other_list = @admin.lists.find_or_create_by(name: "Home Depot")
    @user = @admin
  end

  context "as non-admin" do
    before {
      @user = User.find_or_create_by!(username: :guest_test) { |u|
        u.password = :password
        u.password_confirmation = :password
        u.role = :guest
      }
      @user.update!(role: :guest)
    }
    # disallow: fn, car, log
    # allows: list

    it "does not allow many functions" do
      expect(speak("Start the car")).to eq("Sorry, you can't do that.")
    end
  end

  context "with regular words as admin" do
    it "responds" do
      expect(speak("Do my homework")).to eq("I don't know how to do your homework, sir.")
      expect(::Parsing::Text::IM_HERE_QUESTION_RESPONSES.map { |r| ::Parsing::Text.decorate(r) }).to include(speak("You there?"))
    end

    it "says hi" do
      expect(speak("say hi")).to eq("hi")
    end
  end

  context "with quoted payload spans" do
    # Incantation-authored payloads like Universal.command("Ping me \"agenda add ...\"")
    # must NOT have their quoted contents re-interpreted as :incant commands.
    describe ".strip_quoted_spans" do
      it "removes double-quoted spans" do
        expect(Incantation.strip_quoted_spans('Ping me "agenda add foo"')).to eq("Ping me")
      end

      it "removes smart-quoted spans" do
        expect(Incantation.strip_quoted_spans("Ping me “agenda add foo”")).to eq("Ping me")
      end

      it "preserves single quotes / apostrophes" do
        expect(Incantation.strip_quoted_spans("what's on John's list")).to eq("what's on John's list")
      end

      it "returns blank/nil untouched" do
        expect(Incantation.strip_quoted_spans(nil)).to be_nil
        expect(Incantation.strip_quoted_spans("")).to eq("")
      end
    end

    it "does not invoke :incant attunements against content inside quoted spans" do
      agenda_spell = Spell.create!(
        user:       @admin,
        name:       "Test Agenda Add",
        attunement: 'incant:/^agenda add (?<name>.+)$/',
        code:       "x = String.new(\"matched\")::String\n",
      )

      fired = []
      allow_any_instance_of(Spell).to receive(:execute).and_wrap_original { |orig, *args|
        fired << orig.receiver.id
        orig.call(*args)
      }

      Incantation.speak(@admin, 'Ping me "Agenda add should always be future"')

      expect(fired).not_to include(agenda_spell.id)
    ensure
      agenda_spell&.destroy
    end
  end

  context "with lists" do
    it "can add items to a named list however it is phrased" do
      ["add miter saw to home depot", "add miter saw home depot"].each { |words|
        expect(speak(words)).to eq("Home Depot:\n - miter saw"), words
        @other_list.reload.list_items.destroy_all
      }
      expect(speak("add miter saw to my home depot list")).to eq("Home Depot:\n - miter saw")
      # `@other_list` is built in before(:context) and outlives every example,
      # so its association cache can still hold rows another example loaded and
      # then rolled back. `pluck` reads that cache when the relation is loaded.
      expect(@other_list.reload.list_items.pluck(:name)).to include("miter saw")
    end

    it "can retrieve lists, by name or as a question" do
      @other_list.list_items.create(name: "Hammer")

      expect(speak("home depot")).to eq("Home Depot:\n - Hammer")
      expect(speak("What's on my Home Depot list?")).to eq("Home Depot:\n - Hammer")
    end

    it "can remove items from a list" do
      @other_list.list_items.create(name: "Hammer")

      expect(speak("remove hammer from home depot")).to eq("Home Depot:\n<No items>")
    end

    it "can add (multiple) items to the default list" do
      expect(speak("add salt and baking powder")).to eq("TODO:\n - baking powder\n - salt")
    end

    it "can add a list of items to the default list" do
      expect(speak("add salt, baking powder, and eggs to my list")).to eq("TODO:\n - eggs\n - baking powder\n - salt")
    end
  end

  context "with car" do
    address = "123 fake street"
    actions = {
      start_car:     {
        res:  "Starting car",
        opts: [
          "start climate",
          "start the car",
          "start my car",
          "turn my car on",
          "car on",
        ],
      },
      off_car:       {
        res:  "Stopping car",
        opts: [
          "stop the car",
          "turn my car off",
          "car off",
        ],
      },
      honk:          {
        res:  "Honking the horn",
        opts: [
          "honk the horn",
          "honk horn",
          "honk",
          "horn",
        ],
      },
      defrost:       {
        others: [:start_car, [:set_temp, 82], :heat_driver, :heat_passenger],
        res:    "Defrosting the car",
        opts:   [
          "defrost my car",
          "defrost",
        ],
      },
      doors:         {
        res:  "Unlocking car doors",
        opts: [
          "unlock my car",
          "unlock my car doors",
          "unlock doors",
        ],
      },
      windows:       {
        res:  "Opening car windows",
        opts: [
          "vent",
          "vent car",
          "open my car windows",
          "open windows",
        ],
      },
      pop_boot:      {
        res:  "Popping the boot",
        opts: [
          "boot",
          "pop boot",
          "pop trunk",
          "Open the car trunk!",
        ],
      },
      x_pop_boot:    { # x_ allows multiple keys at the same time
        res:  "Closing the boot",
        opts: [
          "close boot",
          "close the boot",
          "close the trunk",
        ],
      },
      sentry:        {
        res:  "Turning sentry mode on",
        opts: [
          "sentry on",
          "turn on sentry",
          "turn sentry mode on",
        ],
      },
      x_sentry:      {
        res:  "Turning sentry mode off",
        opts: [
          "sentry off",
          "turn off sentry mode",
        ],
      },
      charge_port:   {
        res:  "Opening the charge port",
        opts: [
          "open the charge port",
          "open charge port",
        ],
      },
      x_charge_port: {
        res:  "Closing the charge port",
        opts: [
          "close the charge port",
        ],
      },
      charging:      {
        res:  "Stopping charging",
        opts: [
          "stop charging the car",
          "car stop charging",
        ],
      },
      steering_heat: {
        res:  "Turning steering wheel heat on",
        opts: [
          "turn on the car steering wheel heat",
        ],
      },
      seat_heat:     {
        res:  "Turning off passenger seat heater",
        opts: [
          "turn off the passenger seat heat",
        ],
      },
      pop_frunk:     {
        res:  "Opening frunk",
        opts: [
          "frunk",
          "pop frunk",
          "open the car frunk",
        ],
      },
      set_temp:      {
        others: [:start_car, [:set_temp, 71]],
        res:    "Car temp set to 71",
        opts:   [
          "car 71",
          "car temp 71",
          "set car temp 71",
        ],
      },
      heat:          {
        skip:   true,
        others: [:start_car, [:set_temp, 82], :heat_driver, :heat_passenger, :defrost],
        res:    "Defrosting the car",
        opts:   [
          "warm my car",
          "Heat my car",
          "car heat",
        ],
      },
      cool:          {
        skip:   true,
        others: [:start_car, [:set_temp, 59]],
        res:    "Car temp set to 59",
        opts:   [
          "cool my car",
          "car cool",
        ],
      },
      navigate:      {
        res:  "Navigating to #{address} — about 1 hour away",
        opts: [
          address.to_s,
          " go to #{address}",
          "Navigate #{address}",
          "Take me to #{address}",
        ],
      },
    }

    def stub_control(name)
      double(name, vin: 1, vehicle_data: {}, cached_vehicle_data: {}).tap { |control|
        allow(TeslaControl).to receive(:new).and_return(control)
        allow(control).to receive(:loc)
        allow(control).to receive(:start_car)
      }
    end

    actions.each do |action, data|
      action = action.to_s.gsub(/x+_/, "").to_sym
      it "can #{action} from each phrasing", :aggregate_failures do
        data[:opts].each do |opt|
          control = stub_control("TeslaControl for #{opt.inspect}")
          data[:others]&.each do |k, args|
            expect(control).to receive(k).with(*args) if args.present?
            expect(control).to receive(k) if args.blank?
          end
          unless data[:others]&.any? { |o| o.is_a?(Array) ? o[0] == action : o == action }
            expect(control).to receive(action) unless data[:skip]
          end
          expect(speak(opt)).to eq(data[:res]), opt
        end
      end
    end

    specific_actions = {
      "take me home"          => {
        res:  "Navigating to home — about 1 hour away",
        stub: [[:navigate, "4512 W Bartlett Dr, Herriman, UT 84096"]],
      },
      "take me to PT"         => {
        res:  "Navigating to PT — about 1 hour away",
        stub: [[:navigate, "12197 S Draper Gate Dr., Ste B, Draper, UT 84020"]],
      },
      "take me to home depot" => {
        res:  "Navigating to home depot — about 1 hour away",
        stub: [[:navigate, "3852 13400 S, Riverton, UT 84065"]],
      },
      "go to Home Depot"      => {
        res:  "Navigating to Home Depot — about 1 hour away",
        stub: [[:navigate, "3852 13400 S, Riverton, UT 84065"]],
      },
    }

    it "carries the direction through to the car", :aggregate_failures do
      {
        "close the trunk"                  => [:pop_boot, :close],
        "shut the car trunk"               => [:pop_boot, :close],
        "open the trunk"                   => [:pop_boot, :open],
        "stop charging the car"            => [:charging, :stop],
        "sentry off"                       => [:sentry, false],
        "close the charge port"            => [:charge_port, :close],
        "turn off the passenger seat heat" => [:seat_heat, :passenger, 0],
      }.each do |said, (method, *args)|
        control = stub_control("TeslaControl for #{said.inspect}")
        expect(control).to receive(method).with(*args)
        speak(said)
      end
    end

    it "navigates to named places at their stored address", :aggregate_failures do
      specific_actions.each do |action, data|
        control = stub_control("TeslaControl for #{action.inspect}")
        data[:stub].each { |k, args| expect(control).to receive(k).with(args) }
        expect(speak(action)).to eq(data[:res]), action
      end
    end
  end

  context "with texts" do
    actions = {
      "Send me a text saying go running"            => "Go running",
      "Message me hype train"                       => "Hype train",
      "Send me a msg that says time to go shopping" => "Time to go shopping",
      "Text me go do something"                     => "Go do something",
    }

    it "texts the message out of each phrasing, or nil when there is none", :aggregate_failures do
      sent = []
      allow(SmsWorker).to receive(:perform_async) { |*args| sent << args }

      actions.merge("Text me" => nil).each do |action, msg|
        expect(speak(action)).to eq("Sending you a text saying: #{msg}"), action
        expect(sent.last).to eq(["3852599640", msg]), action
      end
    end
  end

  context "with pings" do
    before do
      $ping_calls = []
      # Replace the module method entirely to avoid Ruby 3.2 kwargs conversion issues
      # with RSpec stubs. The hash { title: msg } gets interpreted as kwargs by Ruby 3.2
      # when using RSpec's `allow/expect` stubs.
      WebPushNotifications.define_singleton_method(:send_to) { |user, payload={}, channel: :speak|
        $ping_calls << [user, payload]
      }
    end

    after do
      $ping_calls = nil
      # Restore the module_function singleton copy that our override shadowed.
      # Removing only the singleton would also strip the module_function copy,
      # making WebPushNotifications.respond_to?(:send_to) false and breaking
      # verify_partial_doubles in any later spec that stubs send_to.
      WebPushNotifications.singleton_class.remove_method(:send_to)
      WebPushNotifications.send(:module_function, :send_to)
    end

    actions = {
      "Send me a ping saying go running"  => "Go running",
      "Ping me go do something"           => "Go do something",
      "Ping me The garage was left open." => "The garage was left open.",
    }

    it "pings the parsed title to the user for each phrasing", :aggregate_failures do
      @admin.lists.find_or_create_by(name: "Shopping")

      actions.merge(
        "Ping me"                                                             => nil,
        # Quoted content is the payload: never a list command, never a vow.
        'Ping me "add fries to shopping"'                                     => "Add fries to shopping",
        "Ping me \u201Cadd fries to shopping\u201D"                           => "Add fries to shopping",
        'Ping me "Not done: buy groceries at 3pm, finish report by tomorrow"' => "Not done: buy groceries at 3pm, finish report by tomorrow",
        # Inch marks survive, inside or outside a quoted span.
        'Ping me Baby Gate 3\'4 ⅞"'                                           => "Baby Gate 3'4 ⅞\"",
        'Ping me cut board 11" x 12 1/4"'                                     => 'Cut board 11" x 12 1/4"',
        'Ping me "Not done: Baby Gate 3\'4 ⅞"'                                => "Not done: Baby Gate 3'4 ⅞",
      ).each do |action, msg|
        expect(speak(action)).to eq("Sending you a ping saying: #{msg}"), action
        expect($ping_calls.last[0]).to be_a(User)
        expect($ping_calls.last[1][:title]).to eq(msg), action
      end
      expect(@admin.lists.find_by(name: "Shopping").list_items).to be_empty
    end

    it "does not make a vow when quoted content contains newlines with time-like text" do
      result = speak("Ping me \"Not done:\nbuy groceries at 3pm\nfinish report\"")
      expect(result).to start_with("Sending you a ping saying:")
      expect($ping_calls.last[1][:title]).to include("buy groceries at 3pm")
    end

    it "vows a ping with quoted content for later without touching the list" do
      @admin.lists.find_or_create_by(name: "Shopping")
      expect(::Arcana::Vows).to receive(:add_vow).with(
        @admin.id,
        Time.zone.local(2022, 6, 24, 16, 30),
        :command,
        { words: 'ping me "add fries to shopping"' },
      )
      speak('ping me "add fries to shopping" at 4:30')
    end
  end

  context "with printer" do
    actions = {
      "turn my printer on"          => ["Pre-heating your printer", :pre],
      "preheat printer"             => ["Pre-heating your printer", :pre],
      "turn printer off"            => ["Cooling your printer", :cool],
      "move printer back and forth" => ["Moving the print head back and forth 10mm", :move, :move],
      "move printer side to side"   => ["Moving the print head side to side 10mm", :move, :move],
      "move printer up and down"    => ["Moving the print head up and down 10mm", :move, :move],
      "printer up"                  => ["Moving the print head up 10mm", :move],
      "home printer"                => ["Homing printer head", :home],
    }

    it "sends the printer the commands each phrasing asks for", :aggregate_failures do
      calls = []
      %i[pre cool move home].each { |cmd| allow(PrinterApi).to receive(cmd) { calls << cmd } }

      actions.each do |action, (msg, *cmds)|
        calls.clear
        expect(speak(action)).to eq(msg), action
        expect(calls).to eq(cmds), action
      end
    end
  end

  context "with action events" do
    it "can add action events" do
      expect(speak("log thing")).to eq("Logged Thing")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
    end

    it "can add action events with note" do
      expect(speak("log thing sup")).to eq("Logged Thing (sup)")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
      expect(@admin.action_events.pluck(:notes)).to include("sup")
    end

    it "can add action events with time" do
      expect(speak("Log thing at 4:52")).to eq("Logged Thing [Today 4:52 AM]")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
      expect(@admin.action_events.pluck(:timestamp)).to include(Time.zone.local(2022, 6, 24, 4, 52))
    end

    it "can add action events with fraction" do
      expect(speak("Log thing something x1/2")).to eq("Logged Thing (something x1/2)")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
      expect(@admin.action_events.pluck(:timestamp)).to include(Time.zone.local(2022, 6, 24, 5, 45))
    end

    it "can add action events with relative time" do
      expect(speak("Log thing 10 minutes ago.")).to eq("Logged Thing [Today 5:35 AM]")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
      expect(@admin.action_events.pluck(:timestamp)).to include(Time.zone.local(2022, 6, 24, 5, 35))
    end

    it "can add action events with note and time" do
      expect(speak("log thing sup at 4:52.")).to eq("Logged Thing (sup) [Today 4:52 AM]")
      expect(@admin.action_events.pluck(:name)).to include("Thing")
      expect(@admin.action_events.pluck(:notes)).to include("sup")
      expect(@admin.action_events.pluck(:timestamp)).to include(Time.zone.local(2022, 6, 24, 4, 52))
    end

    it "can add action events with data" do
      expect(speak("log Game Slime Colony {Rocco: 73, Chelsea: 86}")).to eq("Logged Game (Slime Colony)")
      event = @admin.action_events.last
      expect(event.name).to eq("Game")
      expect(event.notes).to eq("Slime Colony")
      expect(event.data).to eq({ "Rocco" => 73, "Chelsea" => 86 })
    end

    it "can add action events with data and time" do
      expect(speak("log Game Slime Colony {Rocco: 73} at 4:52")).to eq("Logged Game (Slime Colony) [Today 4:52 AM]")
      event = @admin.action_events.last
      expect(event.name).to eq("Game")
      expect(event.notes).to eq("Slime Colony")
      expect(event.data).to eq({ "Rocco" => 73 })
      expect(event.timestamp).to eq(Time.zone.local(2022, 6, 24, 4, 52))
    end

    it "can add action events with data only" do
      expect(speak("log Game {score: 100}")).to eq("Logged Game")
      event = @admin.action_events.last
      expect(event.name).to eq("Game")
      expect(event.notes).to be_nil
      expect(event.data).to eq({ "score" => 100 })
    end
  end

  context "with invoke via a vowed command" do
    it "invokes directly, and takes trigger as the same word" do
      expect(speak("invoke whisper-quiet")).to eq("Invoked whisper-quiet")
      expect(speak("trigger whisper-quiet")).to eq("Invoked whisper-quiet")
    end

    it "full roundtrip: vow then run via VowRunnerWorker path" do
      broadcasts = []
      allow(IncantationChannel).to receive(:broadcast_to) { |_user, data| broadcasts << data }

      # Step 1: User says "invoke whisper-quiet in 5 minutes" - makes a vow
      speak("invoke whisper-quiet in 5 minutes")
      vow = @admin.vows.not_started.order(:id).last
      expect(vow).to be_present
      expect(vow.invoke).to eq("command")
      expect(vow.data).to eq({ "words" => "invoke whisper-quiet" })

      # Step 2: Simulate VowRunnerWorker running the vow
      broadcasts.clear
      vow.started!
      ::Arcana.invoke(
        vow.user, vow.invoke,
        { timestamp: vow.execute_at }.merge(vow.data)
      )
      vow.completed!

      speak_response = broadcasts.find { |b| b[:say].present? }
      expect(speak_response).to be_present, "Expected an Incantation broadcast but got: #{broadcasts.inspect}"
      expect(speak_response[:say]).to eq("Invoked whisper-quiet")
    end
  end

  context "with vows" do
    # now Time.local(2022, 6, 24, 5, 45)
    it "can vow a command for later" do
      expect(::Arcana::Vows).to receive(:add_vow).with(@admin.id, 10.minutes.from_now, :command, { words: "add something to list" })
      expect(speak("add something to list in 10 minutes")).to eq("I'll add something to list today at 5:55am")
    end

    it "can vow a command for a time" do
      expect(::Arcana::Vows).to receive(:add_vow).with(@admin.id, Time.zone.local(2022, 6, 24, 21, 45), :command, { words: "add something to list" })
      expect(speak("add something to list at 9:45 PM")).to eq("I'll add something to list today at 9:45pm")
    end

    it "can vow a command with the time in the middle of it" do
      # Arcana::Vows.add_vow(user, execute_at, scope, data)
      expect(Arcana::Vows).to receive(:add_vow).with(
        @admin.id,
        be_within(1.second).of(5.minutes.from_now),
        :command,
        { words: "Text me to do the laundry" },
      )
      expect(speak("Text me in 5 minutes to do the laundry")).to eq("I'll text you to do the laundry today at 5:50am")
    end

    it "can vow a ping with unquoted content" do
      expect(::Arcana::Vows).to receive(:add_vow).with(
        @admin.id,
        Time.zone.local(2022, 6, 24, 16, 30),
        :command,
        { words: "ping me grab headphones" },
      )
      expect(speak("ping me grab headphones at 4:30")).to eq("I'll ping you grab headphones today at 4:30pm")
    end

    # Timestamps are defined as [year, month, day, hour, minute] arrays
    # and evaluated inside each test so Time.zone is set correctly
    actions = {
      # Time.local(2022, 6, 24, 5, 45),
      # If the middle of the day, check "morning" is the next morning and "11:15" does that night
      "tomorrow"                   => [[2022, 6, 25, 12, 0], "tomorrow at noon"], # Default time is noon
      "in an hour"                 => [[2022, 6, 24, 6, 45], "today at 6:45am"],
      "in an hour 20"              => [[2022, 6, 24, 7, 5], "today at 7:05am"],
      "in an hour and 20"          => [[2022, 6, 24, 7, 5], "today at 7:05am"],
      "in an hour and 20 minutes"  => [[2022, 6, 24, 7, 5], "today at 7:05am"],
      "in an hour and a half"      => [[2022, 6, 24, 7, 15], "today at 7:15am"],
      "in 3 and a half hours"      => [[2022, 6, 24, 9, 15], "today at 9:15am"],
      "in 3 hours and 30 minutes"  => [[2022, 6, 24, 9, 15], "today at 9:15am"],
      "3 hours and 30 minutes ago" => [[2022, 6, 24, 2, 15], "today at 2:15am"],
      "in 3.5 hours"               => [[2022, 6, 24, 9, 15], "today at 9:15am"],
      "tonight"                    => [[2022, 6, 24, 22, 0], "today at 10pm"],
      "at 11:15 tomorrow"          => [[2022, 6, 25, 11, 15], "tomorrow at 11:15am"],
      "at 9:15 tomorrow night"     => [[2022, 6, 25, 21, 15], "tomorrow at 9:15pm"],
      "in the morning"             => [[2022, 6, 24, 9, 0], "today at 9am"], # Morning is 9am - same day because it's early
      "at 5:30am"                  => [[2022, 6, 25, 5, 30], "tomorrow at 5:30am"], # Morning is 9am - same day because it's early
      "at 9:45 pm"                 => [[2022, 6, 24, 21, 45], "today at 9:45pm"],
      "tomorrow afternoon"         => [[2022, 6, 25, 15, 0], "tomorrow at 3pm"], # Afternoon is 3pm
      "next wednesday"             => [[2022, 6, 29, 12, 0], "on Wed, Jun 29 at noon"], # Default is noon
      "on wednesday"               => [[2022, 6, 29, 12, 0], "on Wed, Jun 29 at noon"], # Default is noon
      "oct 23"                     => [[2022, 10, 23, 12, 0], "on Sun, Oct 23 at noon"], # Default is noon
      "oct 23, 2022"               => [[2022, 10, 23, 12, 0], "on Sun, Oct 23 at noon"], # Default is noon
      "october 23 25 at 9"         => [[2025, 10, 23, 9, 0], "on Thu, Oct 23, 2025 at 9am"],
    }

    it "parses each time phrase into the vow's time", :aggregate_failures do
      vowed = []
      allow(::Arcana::Vows).to receive(:add_vow) { |*args| vowed << args }

      actions.each do |time_words, (ts_args, rel_time)|
        expect(speak("Do thing #{time_words}")).to eq("I'll do thing #{rel_time}"), time_words
        expect(vowed.last).to eq([@admin.id, Time.zone.local(*ts_args), :command, { words: "Do thing" }]), time_words
      end
    end
  end

  describe "Notify.broadcast :ping" do
    # Sidestep Ruby 3.2 kwargs conversion of `{ title: }` hash literals through
    # RSpec stubs (see the `with pings` context above for the same workaround).
    before do
      $ping_calls = []
      WebPushNotifications.define_singleton_method(:send_to) { |user, payload={}, channel: :speak|
        $ping_calls << [user, payload]
      }
    end

    after do
      $ping_calls = nil
      WebPushNotifications.singleton_class.remove_method(:send_to)
      WebPushNotifications.send(:module_function, :send_to)
    end

    it "passes a single-line message as title only" do
      Notify.broadcast(@admin, "hello", :ping)
      expect($ping_calls.map(&:last)).to eq([{ title: "hello" }])
    end

    it "splits a multi-line message into title (first line) and body (rest)" do
      Notify.broadcast(@admin, "Not done:\nmilk\nbread\neggs", :ping)
      expect($ping_calls.map(&:last)).to eq([{ title: "Not done:", body: "milk\nbread\neggs" }])
    end
  end
end
