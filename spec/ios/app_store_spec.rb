require "tmpdir"
require_relative "../../ios/familiar/app_store"
require_relative "../../ios/agenda/app_store"
require_relative "../../ios/script/app_store/testflight"
require_relative "../../ios/script/app_store/release"
require_relative "../../ios/script/app_store/testers"

RSpec.describe AppStore do
  # App Store Connect as the scripts see it: canned answers by path, every write kept.
  let(:fake_connect) {
    Class.new {
      attr_reader :writes

      def initialize(answers)
        @answers = answers
        @writes = []
      end

      def list(path, _params={}) = @answers.fetch(path, [])
      def get(path, _params={}) = { data: @answers.fetch(path, []) }
      def record(path, _params={}) = @answers[path]

      def create(type, attributes={}, relationships={})
        @writes << [:create, type, attributes, relationships]
        { id: "new-#{type}", type: type.to_s, attributes: attributes }
      end

      def update(type, id, attributes={}, relationships={})
        @writes << [:update, type, id, attributes, relationships]
        { id: id, type: type.to_s, attributes: attributes }
      end

      def post(path, data)
        @writes << [:post, path, data]
        {}
      end
    }
  }
  let(:home) { Dir.mktmpdir("app-store") }
  let(:config) { AppStore::FAMILIAR }
  let(:app) { { id: "app1", type: "apps", attributes: { bundleId: "com.ardesian.arcana-familiar" } } }
  let(:build) {
    attributes = {
      version:                 "7",
      processingState:         "VALID",
      uploadedDate:            (Time.now.utc - 600).iso8601,
      expired:                 false,
      usesNonExemptEncryption: nil,
    }
    { id: "build7", type: "builds", attributes: attributes }
  }

  before {
    stub_const("AppStore::Flow::SETTINGS_DIR", home)
    stub_const("AppStore::Flow::KEYS", File.join(home, "private_keys"))
  }

  after { FileUtils.rm_rf(home) }

  def run(flow, connect, answers)
    flow.instance_variable_set(:@connect, connect)
    flow.instance_variable_set(:@app, app)
    talk(answers) { flow.run }
  end

  def talk(answers)
    $stdin = StringIO.new("#{answers.join("\n")}\n")
    $stdout = StringIO.new
    yield
  rescue Interrupt
    # What the wizard raises on running out of input, and RSpec lets an
    # Interrupt end the whole run without failing anything.
    raise "the flow asked for more answers than the spec gave:\n#{$stdout.string}"
  ensure
    $stdin = STDIN
    $stdout = STDOUT
  end

  def to(type, id) = { type: type, id: id }

  def user(email, first, last, role)
    { id: email, attributes: { username: email, firstName: first, lastName: last, roles: [role] } }
  end

  def json_part(part) = JSON.parse(Base64.urlsafe_decode64(part))

  def write_key(id)
    key = OpenSSL::PKey::EC.generate("prime256v1")
    FileUtils.mkdir_p(AppStore::Flow::KEYS)
    path = File.join(AppStore::Flow::KEYS, "AuthKey_#{id}.p8")
    File.write(path, key.to_pem)
    [key, path]
  end

  it "signs its token with the API key the way Apple checks it" do
    key, path = write_key("ABC123")
    connect = AppStore::Connect.new(key_id: "ABC123", issuer_id: "issuer", key_path: path)

    header, claims, signature = connect.send(:token).split(".")
    raw = Base64.urlsafe_decode64(signature)
    numbers = [raw[0, 32], raw[32, 32]].map { |half|
      OpenSSL::ASN1::Integer.new(OpenSSL::BN.new(half, 2))
    }
    der = OpenSSL::ASN1::Sequence.new(numbers).to_der

    expect(key.verify(OpenSSL::Digest.new("SHA256"), der, "#{header}.#{claims}")).to be(true)
    expect(json_part(header)).to include("alg" => "ES256", "kid" => "ABC123")
    expect(json_part(claims)).to include("iss" => "issuer", "aud" => "appstoreconnect-v1")
  end

  it "lists what a version still needs when Apple won't take it for review" do
    _key, path = write_key("ABC123")
    connect = AppStore::Connect.new(key_id: "ABC123", issuer_id: "issuer", key_path: path)
    required = ->(field) { { title: "Missing", source: { pointer: "/data/attributes/#{field}" } } }
    body = {
      errors: [
        {
          title:  "appStoreVersions with id 'v1' is not in valid state.",
          detail: "This resource cannot be reviewed, please check associated errors to see why.",
          meta:   {
            associatedErrors: {
              "/v1/appStoreVersions/v1":          [required["copyright"]],
              "/v1/ageRatingDeclarations/v1":     [required["gambling"], required["contests"]],
              "/v1/appStoreVersionLocalizations/l1/placements": [
                { title: "App screenshot missing (IPAD_13_PROFILE)." },
              ],
            },
          },
        },
      ],
    }
    response = Net::HTTPConflict.new("1.1", "409", "Conflict")
    allow(response).to receive(:body).and_return(JSON.generate(body))

    expect { connect.send(:answer, response) }.to raise_error(AppStore::Connect::Refused) { |error|
      expect(error.problems).to include(
        "app store version is missing copyright",
        "age rating declaration is missing gambling, contests",
        "App screenshot missing (IPAD_13_PROFILE).",
      )
    }
  end

  it "takes the team key another app on this Mac already set up, rather than making one" do
    write_key("SHARED1")
    File.write(File.join(home, "astra.json"), JSON.generate(key_id: "SHARED1", issuer_id: "iss"))
    flow = AppStore::TestFlight.new(config)

    connect = talk(["y"]) { flow.connect }

    expect(connect).to be_a(AppStore::Connect)
    saved = JSON.parse(File.read(File.join(home, "familiar.json")))
    expect(saved).to include("key_id" => "SHARED1", "issuer_id" => "iss")
  end

  it "signs with the team a Local xcconfig names over the shared one" do
    dir = File.join(home, "app")
    FileUtils.mkdir_p(File.join(dir, "Config"))
    File.write(File.join(dir, "Config/Shared.xcconfig"), "DEVELOPMENT_TEAM = AAAAA11111\n")
    File.write(File.join(dir, "Config/Local.xcconfig"), "DEVELOPMENT_TEAM = BBBBB22222\n")
    local = config.dup
    local.instance_variable_set(:@dir, dir)

    expect(AppStore::TestFlight.new(local).team).to eq("BBBBB22222")
  end

  it "sends the newest build to a new internal group with what to test, adding the team" do
    connect = fake_connect.new(
      "/v1/builds"                            => [build],
      "/v1/builds/build7/preReleaseVersion"   => { attributes: { version: "1.0" } },
      "/v1/users"                             => [
        user("pat@example.com", "Pat", "Lee", "ADMIN"),
        user("sam@example.com", "Sam", "Fox", "SALES"),
      ],
      "/v1/users/pat@example.com/visibleApps" => [{ id: "app1" }],
    )

    run(AppStore::TestFlight.new(config), connect, ["n", "Try the widget", ""])

    group = { name: config.group, isInternalGroup: true, hasAccessToAllBuilds: true }
    tester = { email: "pat@example.com", firstName: "Pat", lastName: "Lee" }
    expect(connect.writes).to contain_exactly(
      [:update, :builds, "build7", { usesNonExemptEncryption: false }, {}],
      [
        :create,
        :betaBuildLocalizations,
        { locale: "en-US", whatsNew: "Try the widget" },
        { build: to("builds", "build7") },
      ],
      [:create, :betaGroups, group, { app: to("apps", "app1") }],
      [:create, :betaTesters, tester, { betaGroups: [to("betaGroups", "new-betaGroups")] }],
    )
  end

  it "asks about someone who can only see other apps, and goes on past anyone Apple won't add" do
    connect = fake_connect.new(
      "/v1/betaGroups/group1/betaTesters"     => [],
      "/v1/users"                             => [
        user("kim@example.com", "Kim", "Ray", "DEVELOPER"),
        user("lou@example.com", "Lou", "Day", "DEVELOPER"),
        user("max@example.com", "Max", "Fry", "DEVELOPER"),
      ],
      "/v1/users/kim@example.com/visibleApps" => [{ id: "other-app" }],
      "/v1/users/lou@example.com/visibleApps" => [{ id: "app1" }],
      "/v1/users/max@example.com/visibleApps" => [{ id: "app1" }],
    )
    def connect.create(type, attributes={}, relationships={})
      if attributes[:email] == "lou@example.com"
        raise AppStore::Connect::Refused.new(409, ["Tester(s) cannot be assigned"])
      end

      super
    end
    flow = AppStore::TestFlight.new(config)
    flow.instance_variable_set(:@connect, connect)
    flow.instance_variable_set(:@app, app)

    said = talk(["n", ""]) {
      flow.send(:testers, { id: "group1" })
      $stdout.string
    }

    expect(connect.writes.map { |write| write[2][:email] }).to eq(["max@example.com"])
    expect(said).to include("Kim Ray (kim@example.com) is on your team for other apps")
  end

  describe "adding a team member who can only see other apps" do
    let(:connect) {
      fake_connect.new(
        "/v1/users"                             => [user("kim@example.com", "Kim", "Ray", "SALES")],
        "/v1/users/kim@example.com/visibleApps" => [{ id: "other-app" }],
      )
    }

    def testers(connect, answers)
      flow = AppStore::TestFlight.new(config)
      flow.instance_variable_set(:@connect, connect)
      flow.instance_variable_set(:@app, app)
      talk(answers) { flow.send(:testers, { id: "group1", type: "betaGroups" }) }
    end

    it "shows them the app and adds them when they're asked about", :aggregate_failures do
      connect.list("/v1/users").first[:attributes][:roles] = ["DEVELOPER"]

      testers(connect, ["y", ""])

      expect(connect.writes).to eq(
        [
          [:post, "/v1/users/kim@example.com/relationships/visibleApps", [to("apps", "app1")]],
          [
            :create,
            :betaTesters,
            { email: "kim@example.com", firstName: "Kim", lastName: "Ray" },
            { betaGroups: [to("betaGroups", "group1")] },
          ],
        ],
      )
    end

    it "adds them, as a developer too, instead of inviting them again when their email is typed" do
      testers(connect, ["Kim@example.com", "y", ""])

      expect(connect.writes.map { |write| write.first(2) }).to eq(
        [
          [:update, :users],
          [:post, "/v1/users/kim@example.com/relationships/visibleApps"],
          [:create, :betaTesters],
        ],
      )
      expect(connect.writes.first[3]).to eq({ roles: ["SALES", "DEVELOPER"] })
    end
  end

  it "registers a new app's bundle id before asking for the app, so New App can offer it" do
    widgets = { attributes: { identifier: "com.ardesian.agenda.widgets" } }
    connect = fake_connect.new("/v1/bundleIds" => [widgets])
    flow = AppStore::TestFlight.new(AppStore::AGENDA)
    flow.instance_variable_set(:@connect, connect)
    allow(flow).to receive(:find_app).and_return(nil, { id: "app1" })

    talk([""]) { flow.app }

    expect(connect.writes).to eq(
      [[:create, :bundleIds, { identifier: "com.ardesian.agenda", name: "Agenda", platform: "IOS" }, {}]],
    )
  end

  it "signs with Xcode's account for the rest of the run once Apple turns the API key down" do
    flow = AppStore::TestFlight.new(AppStore::AGENDA)
    allow(flow).to receive_messages(team: "TEAM123456", settings: { key_id: "K", issuer_id: "I" })
    build = AppStore::Build.new(flow)
    allow(build).to receive(:builds).and_return(home)
    commands = []
    allow(Open3).to receive(:capture2e) { |*command, **|
      commands << command
      refused = commands.size == 1
      output = refused ? "error: Authentication failed: Make sure a bearer token was provided" : ""
      [output, instance_double(Process::Status, success?: !refused)]
    }

    talk([]) {
      build.send(:signed, "Archiving", "xcodebuild", "archive", log: "archive-1")
      build.send(:signed, "Uploading", "xcodebuild", "-exportArchive", log: "upload-1")
    }

    expect(commands.map { |command| command.include?("-authenticationKeyID") }).to eq([true, false, false])
  end

  it "leaves a bundle id that's already registered alone" do
    connect = fake_connect.new("/v1/bundleIds" => [{ attributes: { identifier: "com.ardesian.agenda" } }])
    flow = AppStore::TestFlight.new(AppStore::AGENDA)
    flow.instance_variable_set(:@connect, connect)
    allow(flow).to receive(:find_app).and_return(nil, { id: "app1" })

    talk([""]) { flow.app }

    expect(connect.writes).to be_empty
  end

  describe "adding someone from a calendar's People page" do
    let(:group) { { id: "g1", attributes: { isInternalGroup: true, name: "Agenda team" } } }
    let(:answers) {
      {
        "/v1/apps"                 => [{ id: "app1", type: "apps", attributes: { bundleId: "com.ardesian.agenda" } }],
        "/v1/apps/app1/betaGroups" => [group],
        "/v1/users"                => [user("chelsea@example.com", "Chelsea", "Lopez", "DEVELOPER")],
      }
    }

    def testers(connect)
      flow = AppStore::Testers.new(AppStore::AGENDA)
      flow.instance_variable_set(:@connect, connect)
      allow(flow).to receive(:key_ready?).and_return(true)
      flow
    end

    it "shows a team member the app and makes them a tester", :aggregate_failures do
      connect = fake_connect.new(answers)

      reply = testers(connect).invite!("Chelsea@example.com", "Chelsea", "Lopez")

      expect(reply).to include(ok: true, state: :testing)
      expect(connect.writes.map { |write| write.first(2) }).to eq(
        [
          [:post, "/v1/users/chelsea@example.com/relationships/visibleApps"],
          [:create, :betaTesters],
        ],
      )
    end

    it "invites someone new to the team, seeing only this app" do
      connect = fake_connect.new(answers)

      reply = testers(connect).invite!("lisa@example.com", "Lisa", "Lopez")

      expect(reply).to include(ok: true, state: :team_invited)
      expect(connect.writes).to eq(
        [
          [
            :create,
            :userInvitations,
            {
              email:          "lisa@example.com",
              firstName:      "Lisa",
              lastName:       "Lopez",
              roles:          [AppStore::TestFlight::INVITED_ROLE],
              allAppsVisible: false,
            },
            { visibleApps: [{ type: "apps", id: "app1" }] },
          ],
        ],
      )
    end
  end

  it "leaves a build for Beta App Review while Apple is still reviewing an earlier one" do
    waiting = { attributes: { externalBuildState: "WAITING_FOR_BETA_REVIEW" } }
    connect = fake_connect.new(
      "/v1/betaGroups/g1/builds"              => [{ id: "b4", attributes: { version: "4" } }],
      "/v1/builds/b4/buildBetaDetail"         => waiting,
      "/v1/builds/b5/betaAppReviewSubmission" => nil,
    )
    flow = AppStore::TestFlight.new(AppStore::AGENDA)
    flow.instance_variable_set(:@connect, connect)

    talk([]) { flow.send(:beta_review, { id: "b5" }, { id: "g1" }) }

    expect(connect.writes).to be_empty
  end

  it "opens the outside group's public link and hands it to the site for its invites" do
    connect = fake_connect.new({})
    def connect.update(type, id, attributes={}, relationships={})
      super
      link = "https://testflight.apple.com/join/Cal123"
      { id: id, type: type.to_s, attributes: attributes.merge(publicLink: link) }
    end
    outside = AppStore::AGENDA.dup
    outside.instance_variable_set(:@external_group, "Members")
    outside.instance_variable_set(:@site_app, :agenda)
    flow = AppStore::TestFlight.new(outside)
    flow.instance_variable_set(:@connect, connect)
    sent = nil
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("ARCANA_API_KEY", nil).and_return("key")
    allow(Net::HTTP).to receive(:start) { |*, &block|
      http = instance_double(Net::HTTP)
      allow(http).to receive(:request) { |request|
        sent = URI.decode_www_form(request.body).to_h
        Net::HTTPOK.new("1.1", "200", "OK")
      }
      block.call(http)
    }

    talk([]) { flow.send(:public_link, { id: "g1", attributes: { publicLinkEnabled: false } }) }

    opened = { publicLinkEnabled: true, publicLinkLimitEnabled: false }
    expect(connect.writes).to eq([[:update, :betaGroups, "g1", opened, {}]])
    expect(sent).to eq("app" => "agenda", "url" => "https://testflight.apple.com/join/Cal123")
  end

  it "hands the site the store's link once Apple releases a version by itself, and only once" do
    version = { id: "v1", type: "appStoreVersions", attributes: { versionString: "1.0" } }
    version[:attributes][:appVersionState] = "READY_FOR_DISTRIBUTION"
    connect = fake_connect.new("/v1/apps/app1/appStoreVersions" => [version])
    told = []
    release = AppStore::Release.new(config)
    allow(release).to receive(:tell_site) { |what, **fields| told << [what, fields] }

    run(release, connect, [""])

    link = "https://apps.apple.com/app/id#{app[:id]}"
    expect(told).to eq([[:expiry, { released: true }], [:link, { url: link }]])
    expect(JSON.parse(File.read(release.send(:settings_path)))).to include("handed_out" => "v1")
    expect(release.send(:newly_live?, [version])).to be(false)
  end

  it "fills in a first version's listing and review details from the answers and submits it" do
    File.write(File.join(home, "familiar.json"), JSON.generate(done: %w[app_privacy pricing unlisted]))
    version = { id: "v1", type: "appStoreVersions", attributes: { versionString: "1.0" } }
    version[:attributes][:appVersionState] = "PREPARE_FOR_SUBMISSION"
    english = ->(id) { [{ id: id, attributes: { locale: "en-US" } }] }
    info = [{ id: "info1", attributes: { state: "PREPARE_FOR_SUBMISSION" } }]
    rating = { attributes: { gambling: false } }
    shots = [{ id: "set1", attributes: { screenshotDisplayType: "APP_IPHONE_67" } }]
    connect = fake_connect.new(
      "/v1/apps/app1/appStoreVersions"                          => [version],
      "/v1/builds"                                              => [build],
      "/v1/appStoreVersions/v1/appStoreVersionLocalizations"    => english["loc1"],
      "/v1/apps/app1/appInfos"                                  => info,
      "/v1/appInfos/info1/appInfoLocalizations"                 => english["infoloc1"],
      "/v1/appInfos/info1/ageRatingDeclaration"                 => rating,
      "/v1/appStoreVersionLocalizations/loc1/appScreenshotSets" => shots,
      "/v1/appScreenshotSets/set1/appScreenshots"               => [{ id: "shot1" }],
    )
    review = ["Pat", "Lee", "+1 555 555 5555", "pat@example.com", "demo@example.com", "secret", ""]

    answers = ["1.0", "y", *[""] * 7, *review, "", "y"]
    run(AppStore::Release.new(config), connect, answers)

    expect(connect.writes).to include(
      [:update, :appStoreVersions, "v1", {}, { build: to("builds", "build7") }],
      [
        :update,
        :appInfoLocalizations,
        "infoloc1",
        { privacyPolicyUrl: "https://ardesian.com/privacy-policy" },
        {},
      ],
      [:update, :appInfos, "info1", {}, { primaryCategory: to(:appCategories, "PRODUCTIVITY") }],
      [:update, :apps, "app1", { contentRightsDeclaration: :DOES_NOT_USE_THIRD_PARTY_CONTENT }, {}],
      [:update, :reviewSubmissions, "new-reviewSubmissions", { submitted: true }, {}],
      [:update, :appStoreVersions, "v1", { copyright: "#{Time.now.year} Ardesian" }, {}],
    )
    listing = connect.writes.find { |write| write[1] == :appStoreVersionLocalizations }
    expect(listing[3]).to include(description: config.description, keywords: config.keywords)
    details = connect.writes.find { |write| write[1] == :appStoreReviewDetails }[2]
    expect(details).to include(contactEmail: "pat@example.com", demoAccountPassword: "secret")
    expect(details).to include(demoAccountRequired: true)
    expect(details[:notes]).to eq("#{config.review_notes} #{AppStore::Release::UNLISTED_NOTE}")
    expect(connect.writes).to include([:update, :appStoreVersions, "v1", { releaseType: "MANUAL" }, {}])
  end

  it "takes the unlisted request out of a listed app's review notes" do
    listed = AppStore::AGENDA
    detail = { id: "detail1", attributes: { notes: "Sign in. #{AppStore::Release::UNLISTED_NOTE}" } }
    connect = fake_connect.new("/v1/appStoreVersions/v2/appStoreReviewDetail" => detail)
    release = AppStore::Release.new(listed)
    release.instance_variable_set(:@connect, connect)
    version = { id: "v2", type: "appStoreVersions" }

    review = ["Pat", "Lee", "+1 555 555 5555", "pat@example.com", "demo@example.com", "secret", ""]
    talk(review) { release.send(:review_details, version, [version]) }

    details = connect.writes.find { |write| write[1] == :appStoreReviewDetails }
    expect(details[3][:notes]).to eq("Sign in.")
  end
end
