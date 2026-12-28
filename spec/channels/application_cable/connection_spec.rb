require "rails_helper"

RSpec.describe ApplicationCable::Connection do
  let(:user) { FactoryBot.create(:user) }
  let(:session_key) { Rails.application.config.session_options[:key] }

  # `plain` is what a client can write itself: a cookie nobody signed.
  def build_conn(signed: {}, encrypted: {}, plain: {}, headers: {})
    conn = ApplicationCable::Connection.allocate

    cookie_jar = Class.new do
      def initialize(signed_h, encrypted_h, plain_h)
        @signed = signed_h.with_indifferent_access
        @encrypted = encrypted_h.with_indifferent_access
        @plain = plain_h.with_indifferent_access
      end
      def signed = @signed
      def encrypted = @encrypted
      def permanent = @plain
      def [](key) = @plain[key]
    end.new(signed, encrypted, plain)

    conn.define_singleton_method(:cookies) { cookie_jar }
    conn.define_singleton_method(:request) { OpenStruct.new(headers: headers, parameters: {}) }
    conn
  end

  it "connects via the signed current_user_id cookie" do
    conn = build_conn(signed: { current_user_id: user.id })

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  it "falls back to the domain-scoped session cookie when the signed cookie is missing" do
    conn = build_conn(encrypted: { session_key => { "current_user_id" => user.id } })

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  it "never connects on a bare user id cookie" do
    conn = build_conn(plain: { current_user_id: user.id, user_id: user.id })
    expect(conn).to receive(:reject_unauthorized_connection)

    conn.send(:find_verified_user)
  end

  it "connects as the session's person, whatever the signed cookie says" do
    other = FactoryBot.create(:user)
    conn = build_conn(
      signed:    { current_user_id: other.id },
      encrypted: { session_key => { "current_user_id" => user.id } },
    )

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  it "rejects when no auth source is present" do
    conn = build_conn
    expect(conn).to receive(:reject_unauthorized_connection)

    conn.send(:find_verified_user)
  end

  it "connects via a bearer API key" do
    key = user.api_keys.create!(name: "Dashboard")
    conn = build_conn(headers: { "HTTP_AUTHORIZATION" => "Bearer #{key.key}" })

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  # An API key is hex, and `user_from_headers` base64-decodes it; a decoded key
  # can contain a colon without being basic auth. This key is pinned because it
  # decodes to one.
  it "connects with a key whose bytes happen to contain a colon" do
    key = user.api_keys.create!(name: "Unlucky", key: "07431DF91B793A558680A6FA9A8AB5A6")
    expect(Base64.decode64(key.key)).to include(":")
    conn = build_conn(headers: { "HTTP_AUTHORIZATION" => "Bearer #{key.key}" })

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  it "connects the Mini's dashboard as the owner with the Mac agent's secret, and nobody with a wrong one" do
    allow(MacAgent).to receive(:valid_secret?).and_return(false)
    allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)

    expect(build_conn(headers: { "HTTP_X_MAC_AGENT_SECRET" => "shh" }).send(:user_from_mac_agent_secret)).to eq(User.me)
    expect(build_conn(headers: { "HTTP_X_MAC_AGENT_SECRET" => "nope" }).send(:user_from_mac_agent_secret)).to be_nil
    expect(build_conn.send(:user_from_mac_agent_secret)).to be_nil
  end

  it "still accepts genuine basic auth" do
    user.update!(password: "correct-horse", password_confirmation: "correct-horse")
    token = Base64.encode64("#{user.username}:correct-horse")
    conn = build_conn(headers: { "HTTP_AUTHORIZATION" => "Basic #{token}" })

    expect(conn.send(:find_verified_user)).to eq(user)
  end

  # A socket outlives the request that opened it, so a key that's been turned
  # off getting one is a key that keeps listening for as long as it stays open.
  it "rejects a bearer API key that's been disabled" do
    key = user.api_keys.create!(name: "Old laptop")
    key.update!(enabled: false)
    conn = build_conn(headers: { "HTTP_AUTHORIZATION" => "Bearer #{key.key}" })
    expect(conn).to receive(:reject_unauthorized_connection)

    conn.send(:find_verified_user)
  end
end
