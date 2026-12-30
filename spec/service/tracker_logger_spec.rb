RSpec.describe TrackerLogger do
  let(:request) {
    ActionDispatch::TestRequest.create.tap { |req|
      req.env["REQUEST_METHOD"] = "GET"
      req.env["REQUEST_PATH"] = "/chores/icons/signature"
      req.env["REMOTE_ADDR"] = "203.0.113.30"
      req.env["action_dispatch.request.parameters"] = {}
    }
  }

  before { allow(Rails.env).to receive(:production?).and_return(true) }

  it "stamps the visit count as it stood before this request, counted against the IP" do
    described_class.log_request(request)
    expect(LogTracker.last.ip_count).to eq(0)
    expect(IpVisit.find_by(ip_address: "203.0.113.30").visit_count).to eq(1)

    described_class.log_request(request)
    expect(LogTracker.last.ip_count).to eq(1)
  end

  # Counting log_trackers is a full scan of a very large table, so the count
  # is kept alongside instead of derived.
  it "never reads log_trackers to work the count out" do
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload|
      queries << payload[:sql]
    }
    described_class.log_request(request)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    expect(queries.grep(/SELECT COUNT.*FROM "?log_trackers/i)).to be_empty
    expect(queries.grep(/FROM "?log_trackers/i)).to be_empty
  end

  it "skips logging entirely outside production" do
    allow(Rails.env).to receive(:production?).and_return(false)

    expect { described_class.log_request(request) }.not_to change(LogTracker, :count)
    expect(IpVisit.count).to eq(0)
  end

  describe "credentials" do
    let(:secret) { "s3cr3t-value-1234567890" }

    def log(path, headers: {}, **options)
      rack = Rack::MockRequest.env_for(path, { method: "POST" }.merge(options)).merge(headers)
      req = ActionDispatch::Request.new(rack)
      rack["REQUEST_PATH"] = req.path
      rack["REQUEST_URI"] = req.fullpath
      rack["RAW_POST_DATA"] = req.raw_post
      sent = req.query_parameters.merge(req.request_parameters)
      rack["action_dispatch.request.parameters"] = sent
      described_class.log_request(req)
      LogTracker.last
    end

    it "saves no trace of one in any column, and leaves the row readable" do
      row = log(
        "/webhooks/arcana?token=#{secret}&page=2",
        input:          { user: { password: secret, name: "Rocco" }, text: "Say \"hi\"" }.to_json,
        "CONTENT_TYPE" => "application/json",
        headers:        {
          "HTTP_COOKIE"        => "_session=#{secret}",
          "HTTP_AUTHORIZATION" => "Bearer #{secret}",
          "HTTP_USER_AGENT"    => "Familiar/1.0",
        },
      )

      expect(row.attributes.to_s).not_to include(secret)
      expect(row.headers_json).to include(
        "HTTP_COOKIE"        => "[[REDACTED]]",
        "HTTP_AUTHORIZATION" => "[[REDACTED]]",
        "HTTP_USER_AGENT"    => "Familiar/1.0",
        "QUERY_STRING"       => "token=[[REDACTED]]&page=2",
      )
      expect(row.params_json).to include(
        "page"  => "2",
        "token" => "[[REDACTED]]",
        "text"  => "Say \"hi\"",
        "user"  => { "password" => "[[REDACTED]]", "name" => "Rocco" },
      )
      body = JSON.parse(row.body_json)
      expect(body).to eq(
        "user" => { "password" => "[[REDACTED]]", "name" => "Rocco" },
        "text" => "Say \"hi\"",
      )
      expect(JSON.parse(row.headers_json["RAW_POST_DATA"])).to eq(body)
    end

    it "covers a sign-in form" do
      row = log("/login", params: { user: { username: "rocco", password: secret } })

      expect(row.attributes.to_s).not_to include(secret)
      expect(row.body_json).to include("rocco", "[[REDACTED]]")
    end

    it "covers a JSON body sent as a form" do
      row = log("/webhooks/arcana", input: { password: "ab&#{secret}=1" }.to_json)

      expect(row.attributes.to_s).not_to include(secret)
    end
  end
end
