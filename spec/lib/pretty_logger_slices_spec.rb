require "rails_helper"

RSpec.describe PrettyLoggerSlices do
  def logged(path, params, headers={})
    request = instance_double(
      ActionDispatch::Request,
      path:                path,
      headers:             headers,
      request_parameters:  params.as_json,
      filtered_parameters: params.with_indifferent_access.except(:action),
    )
    PrettyLogger::RequestLogger.new(request: request).params.as_json.deep_symbolize_keys
  end

  it "keeps only what says what happened on a GitHub push, with the event" do
    shown = logged(
      "/webhooks/github",
      {
        ref:         "refs/heads/master",
        after:       "cbad716",
        repository:  { id: 1, owner: { avatar_url: "https://x", login: "Rockster160" } },
        head_commit: { message: "Better naming", tree_id: "abc", author: { email: "a@b" } },
        sender:      { login: "Rockster160", avatar_url: "https://x" },
      },
      { "X-GitHub-Event" => "push" },
    )

    expect(shown).to eq(
      event:       "push",
      ref:         "refs/heads/master",
      after:       "cbad716",
      head_commit: { message: "Better naming" },
      sender:      { login: "Rockster160" },
    )
  end

  it "keeps a workflow job's name and where it got to" do
    shown = logged(
      "/webhooks/github",
      {
        action:       "completed",
        workflow_job: { id: 1, name: "deploy", status: "completed", conclusion: "success", steps: [{ name: "x" }] },
      },
      { "X-GitHub-Event" => "workflow_job" },
    )

    expect(shown).to eq(
      event:        "workflow_job",
      action:       "completed",
      workflow_job: { name: "deploy", status: "completed", conclusion: "success" },
    )
  end

  it "keeps only the fields a Tesla telemetry record changed" do
    shown = logged(
      "/webhooks/tesla_telemetry",
      {
        msg:      "record_payload",
        data:     { CreatedAt: "2026-11-17T18:07:26Z", IsResend: false, VehicleSpeed: 34, Vin: "5YJ3E1EA9NF355991" },
        metadata: { txid: "53f7f0cf", receivedat: "1794938846660" },
        context:  "fleet-telemetry",
        vin:      "5YJ3E1EA9NF355991",
      },
    )

    expect(shown).to eq(VehicleSpeed: 34)
  end

  it "says a Tesla record was resent, and reduces a route to its length" do
    shown = logged(
      "/webhooks/tesla_telemetry",
      { msg: "record_payload", data: { IsResend: true, RouteLine: "a~b`c@d" * 300, Vin: "5YJ" } },
    )

    expect(shown).to eq(IsResend: true, RouteLine: "2100c polyline")
  end

  it "keeps what was said to Alexa and which Echo heard it" do
    shown = logged(
      "/api/v1/alexa",
      {
        version: "1.0",
        session: { new: true, sessionId: "amzn1.echo-api.session.364b", user: { userId: "amzn1.ask.account.AMA3" } },
        context: {
          System: {
            application: { applicationId: "amzn1.ask.skill.a405" },
            device:      { deviceId: "amzn1.ask.device.AMAX", supportedInterfaces: {} },
            apiEndpoint: "https://api.amazonalexa.com",
          },
        },
        request: {
          type:      "IntentRequest",
          requestId: "amzn1.echo-api.request.dd82",
          locale:    "en-US",
          intent:    {
            name:  "SpeakPhrases",
            slots: {
              control: { name: "control", value: "set", resolutions: { resolutionsPerAuthority: [] } },
              device:  { name: "device", value: "the garage to open" },
            },
          },
        },
      },
    )

    expect(shown).to eq(
      request: {
        type:   "IntentRequest",
        intent: { name: "SpeakPhrases", slots: { control: { value: "set" }, device: { value: "the garage to open" } } },
      },
      context: { System: { device: { deviceId: "amzn1.ask.device.AMAX" } } },
    )
  end

  it "keeps why an Alexa session ended badly" do
    error = { type: "INVALID_RESPONSE", message: "An exception occurred while dispatching the request to the skill." }
    shown = logged(
      "/api/v1/alexa",
      { request: { type: "SessionEndedRequest", requestId: "amzn1.x", reason: "ERROR", error: error } },
    )

    expect(shown).to eq(request: { type: "SessionEndedRequest", reason: "ERROR", error: error })
  end

  it "slices the same Tesla record when Arcana logs it as an invocation" do
    payload = { msg: "record_payload", data: { CreatedAt: "x", Gear: "D", Vin: "5YJ" }, vin: "5YJ" }

    expect(described_class.for_scope(:tesla, payload)).to eq(Gear: "D")
    expect(described_class.for_scope(:email, payload)).to eq(payload)
  end

  it "leaves every other request whole" do
    expect(logged("/webhooks/battery", { level: 80, charging: true })).to eq(level: 80, charging: true)
  end

  describe "a server report" do
    let(:user) { User.me }
    let(:report) {
      {
        report: {
          PKUT: {
            memory_used_mb:  1463,
            memory_total_mb: 1967,
            cpu:             2.0,
            load:            0.01,
            disk:            17,
            latency:         0,
            timestamp:       1_796_673_422,
          },
        },
      }
    }
    let(:lines) { [] }

    before do
      allow(Notify).to receive(:log) { |*messages| lines << messages.join.gsub(/\e\[[\d;]*m/, "") }
      Spell.create!(
        user:       user,
        name:       "Report Server stats",
        attunement: "report",
        code:       "data = Universal.input_data()::Hash\nforward = Monitor.refresh(\"uptime\", data)::Monitor",
        enabled:    true,
      )
      Spell.create!(user: user, name: "Uptime", attunement: "monitor:uptime", code: "// noop", enabled: true)
    end

    it "logs as one line, with nothing from the spells or the monitor it refreshes" do
      ::Arcana::Casting.invoke(user, :report, report)

      expect(lines).to eq(["[report] PKUT lat0 cpu2 mem74 ld0.0 dsk17"])
    end

    it "shows a box once when two sites on it report the same numbers" do
      box = { memory_used_mb: 2435, memory_total_mb: 3915, cpu: 11.0, load: 0.01, disk: 24 }
      ::Arcana::Casting.invoke(
        user,
        :report,
        {
          report: {
            Portfolio: box.merge(latency: 0, timestamp: 1),
            HelpQA:    box.merge(latency: 3, timestamp: 1),
            Broker:    box.merge(disk: 72, latency: 0, timestamp: 1),
          },
        },
      )

      expect(lines).to eq(["[report] Portfolio lat0 cpu11 mem62 ld0.0 dsk24 · Broker lat0 cpu11 mem62 ld0.0 dsk72"])
    end

    it "leaves the next invocation logging as before" do
      ::Arcana::Casting.invoke(user, :report, report)
      ::Arcana::Casting.invoke(user, :monitor, { channel: "uptime" })

      expect(lines.drop(1).first).to start_with("[monitor] ")
      expect(lines.drop(1)).to include(a_string_matching(/\A\[\d+\]monitor:uptime\z/))
    end

    it "skips the request's own block for a report, and keeps it for anything else" do
      written = []
      logger = ->(path, scope) {
        request = instance_double(
          ActionDispatch::Request,
          path:                path,
          method:              "POST",
          ip:                  "10.0.0.1",
          params:              { scope: scope }.with_indifferent_access,
          request_parameters:  {},
          filtered_parameters: {},
        )
        PrettyLogger::RequestLogger.new(request: request).tap { |request_logger|
          allow(request_logger).to receive(:info) { |text| written << text }
        }
      }

      logger.call("/arcana/invoke/report", "report").log_request
      logger.call("/arcana/invoke/hass-sensor", "hass-sensor").log_request

      expect(written.join).not_to include("/arcana/invoke/report")
      expect(written.join).to include("/arcana/invoke/hass-sensor")
    end
  end
end
