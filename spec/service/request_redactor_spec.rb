RSpec.describe RequestRedactor do
  let(:marker) { "[[REDACTED]]" }
  let(:secret) { "s3cr3t-value-1234567890" }

  def headers(sent, body: nil)
    described_class.row(headers: sent, params: {}, body: body, url: "/")[:headers]
  end

  describe "headers" do
    [
      "HTTP_COOKIE",
      "HTTP_AUTHORIZATION",
      "HTTP_PROXY_AUTHORIZATION",
      "HTTP_X_CSRF_TOKEN",
      "HTTP_X_MAC_AGENT_SECRET",
      "HTTP_X_HUB_SIGNATURE",
      "HTTP_X_HUB_SIGNATURE_256",
      "HTTP_X_FINGERPRINT_SECRET",
      "HTTP_SIGNATURE",
      "HTTP_SIGNATURE_256",
      "HTTP_X_API_KEY",
      "HTTP_X_GOOG_CHANNEL_TOKEN",
      "HTTP_USERJWT",
      "HTTP_X_AMZN_GAT_DATA",
    ].each do |name|
      it "blanks #{name} and keeps its name" do
        expect(headers({ name => secret })).to eq(name => marker)
      end
    end

    it "leaves ordinary headers alone" do
      sent = {
        "HTTP_USER_AGENT"            => "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0)",
        "HTTP_ACCEPT"                => "text/html,application/xhtml+xml;q=0.9",
        "HTTP_X_GITHUB_EVENT"        => "pull_request",
        "HTTP_SEC_WEBSOCKET_KEY"     => "dGhlIHNhbXBsZQ==",
        "HTTP_SIGNATURECERTCHAINURL" => "https://s3.amazonaws.com/echo.api/chain",
        "HTTP_X_AGENDA_TAB_ID"       => "4d1c",
        "HTTP_REFERER"               => "https://ardesian.com/lists/5?page=2",
        "REMOTE_ADDR"                => "127.0.0.1",
      }
      expect(headers(sent)).to eq(sent)
    end

    it "blanks credentials in every form of the address" do
      sent = {
        "QUERY_STRING"      => "token=#{secret}&q=a%20b",
        "REQUEST_URI"       => "/x?token=#{secret}&q=a%20b",
        "ORIGINAL_FULLPATH" => "/x?q=a%20b&user%5Bpassword%5D=#{secret}",
        "HTTP_REFERER"      => "https://ardesian.com/x?api_key=#{secret}",
      }

      expect(headers(sent)).to eq(
        "QUERY_STRING"      => "token=#{marker}&q=a%20b",
        "REQUEST_URI"       => "/x?token=#{marker}&q=a%20b",
        "ORIGINAL_FULLPATH" => "/x?q=a%20b&user%5Bpassword%5D=#{marker}",
        "HTTP_REFERER"      => "https://ardesian.com/x?api_key=#{marker}",
      )
    end

    it "redacts RAW_POST_DATA the way it does the body" do
      raw = { token: secret, name: "Milk" }.to_json
      clean = { token: marker, name: "Milk" }.to_json

      expect(headers({ "RAW_POST_DATA" => raw }, body: raw)).to eq("RAW_POST_DATA" => clean)
      expect(headers({ "RAW_POST_DATA" => raw })).to eq("RAW_POST_DATA" => clean)
    end
  end

  describe ".redact_url" do
    it "blanks a token that is part of the path" do
      expect(described_class.redact_url("/scan/#{secret}")).to eq("/scan/#{marker}")
      expect(described_class.redact_url("https://ardesian.com/calendar/join/#{secret}?a=1")).to eq(
        "https://ardesian.com/calendar/join/#{marker}?a=1",
      )
    end

    it "keeps ordinary paths, including a spell's short link" do
      ["/lists/5", "/t/lights", "/g/word-hoard", "/calendar", "/"].each do |path|
        expect(described_class.redact_url(path)).to eq(path)
      end
    end

    it "blanks a one-time OAuth code, and a token inside a wrapped address" do
      expect(described_class.redact_url("/cb?code=#{secret}&state=abc")).to eq(
        "/cb?code=#{marker}&state=abc",
      )
      wrapped = "/x?#{{ exchange_url: "https://a.com/cb?token=#{secret}" }.to_query}"
      expect(described_class.redact_url(wrapped)).not_to include(secret)
    end
  end

  describe ".redact_params" do
    it "blanks credentials at any depth, inside arrays too" do
      params = {
        "user"    => { "password" => secret, "name" => "Rocco" },
        "devices" => [{ "apnsToken" => secret, "kind" => "phone" }, [{ "client_secret" => 12 }]],
        "tokens"  => [secret, secret],
        "api_key" => { "key" => secret },
        "keys"    => { "auth" => secret },
        "otp"     => 123_456,
      }
      expect(described_class.redact_params(params)).to eq(
        "user"    => { "password" => marker, "name" => "Rocco" },
        "devices" => [
          { "apnsToken" => marker, "kind" => "phone" },
          [{ "client_secret" => marker }],
        ],
        "tokens"  => [marker, marker],
        "api_key" => { "key" => marker },
        "keys"    => { "auth" => marker },
        "otp"     => marker,
      )
    end

    it "keeps everything that only looks close" do
      params = {
        "businessName" => "Hotpot",
        "notPresent"   => true,
        "auth_type"    => "guest",
        "keyboard"     => "qwerty",
        "code"         => "Global.print(\"hi there everyone\")",
        "input_tokens" => 120,
        "password"     => "",
        "token"        => nil,
        "author"       => "Rocco",
        "image_url"    => "data:image/png;base64,AAAA",
        "text"         => "My password reset email never came, is the token old?",
      }
      expect(described_class.redact_params(params)).to eq(params)
    end

    it "reaches into JSON and links held in a string" do
      clean = described_class.redact_params(
        "payload" => { secret: secret, city: "Provo" }.to_json,
        "text"    => "https://a.com/x?access_token=#{secret}&page=1 or https://me:#{secret}@b.com",
        "note"    => "curl -H 'Authorization: Bearer #{secret}'",
      )
      expect(clean).to eq(
        "payload" => { secret: marker, city: "Provo" }.to_json,
        "text"    => "https://a.com/x?access_token=#{marker}&page=1 or https://me:#{marker}@b.com",
        "note"    => "curl -H 'Authorization: Bearer #{marker}'",
      )
    end
  end

  describe ".redact_body" do
    it "blanks JSON, and hands back the exact text when there is nothing to blank" do
      expect(described_class.redact_body({ a: [{ password: secret }] }.to_json)).to eq(
        { a: [{ password: marker }] }.to_json,
      )
      plain = "{ \"text\":  \"Don\\u2019t forget \\\"milk\\\"\", \"n\": 1.50 }"
      expect(described_class.redact_body(plain)).to equal(plain)
    end

    it "blanks form bodies and leaves the other pairs as they were sent" do
      body = "utf8=%E2%9C%93&user%5Bpassword%5D=#{secret}&user[name]=Rocco+N&password="
      clean = "utf8=%E2%9C%93&user%5Bpassword%5D=#{marker}&user[name]=Rocco+N&password="

      expect(described_class.redact_body(body, "application/x-www-form-urlencoded")).to eq(clean)
      expect(described_class.redact_body(body)).to eq(clean)
    end

    it "withholds a body that names a credential and can't be parsed" do
      [
        "{\"password\":\"#{secret}",
        "{\"\\u0070assword\":\"#{secret}",
        "password: #{secret}",
        "<login><api_key>#{secret}</api_key></login>",
        "otp = #{secret}",
        "--b\r\nContent-Disposition: form-data; name=\"token\"\r\n\r\n#{secret}\r\n--b--".b,
      ].each do |body|
        expect(described_class.redact_body(body, "text/plain")).to eq("[[REDACTED BODY]]")
      end
    end

    it "keeps an unparseable body with no credential in it" do
      ["Turn off the lights", "{\"text\":\"cut o", "\xFF\xD8binary".b, "<a>1</a>"].each do |body|
        expect(described_class.redact_body(body, "text/plain")).to equal(body)
      end
    end
  end

  it "changes nothing the second time" do
    link = "https://me:#{secret}@b.com/?token=#{secret}"
    row = {
      headers: {
        "HTTP_COOKIE"  => secret,
        "QUERY_STRING" => "token=#{secret}",
        "HTTP_REFERER" => link,
      },
      params:  { "token" => secret, "inner" => { secret: secret }.to_json, "text" => link },
      body:    "token=#{secret}&inner=#{CGI.escape({ secret: secret }.to_json)}",
      url:     "/scan/#{secret}",
    }
    once = described_class.row(**row)

    expect(once.to_s).not_to include(secret)
    expect(described_class.row(**once)).to eq(once)
  end

  it "withholds a field it fails on instead of saving it raw" do
    allow(described_class).to receive(:redact_value).and_raise(ArgumentError)
    row = described_class.row(headers: {}, params: { "a" => "b" }, body: nil, url: "/")

    expect(row).to include(params: "[[REDACTED BODY]]", url: "/")
  end
end
