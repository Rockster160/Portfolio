require "rails_helper"

RSpec.describe "Forgot password", type: :request do
  let(:in_app) { { "User-Agent" => "Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 CalendariOS/1.0" } }
  let!(:user) {
    create(
      :user,
      username:              "lulu",
      email:                 "lulu@example.com",
      password:              "old-password",
      password_confirmation: "old-password",
    )
  }

  before { allow(PasswordResetWorker).to receive(:perform_async) }

  it "is linked from the app's login page" do
    get app_login_path, headers: in_app

    expect(response.body).to include("Forgot password?", app_password_path)
  end

  it "sends a link by username or email, answering the same for no account", :aggregate_failures do
    post app_password_path, params: { account: "LULU" }, headers: in_app
    post app_password_path, params: { account: "lulu@example.com" }, headers: in_app
    sent = response.body
    post app_password_path, params: { account: "nobody" }, headers: in_app

    expect(PasswordResetWorker).to have_received(:perform_async).with(user.id).twice
    expect(response.body).to include("If that account has an email")
    expect(sent).to include("If that account has an email")
  end

  it "mails a link that sets a new password once", :aggregate_failures do
    allow(PasswordResetWorker).to receive(:perform_async).and_call_original
    mail = nil
    allow(ApplicationMailer).to(receive(:password_reset).and_wrap_original { |original, **args|
      original.call(**args).tap { |message| mail = message }
    })
    PasswordResetWorker.new.perform(user.id)
    link = mail.body.decoded[%r{\S+/app/password/reset\?token=\S+}]
    token = Rack::Utils.parse_query(URI(link).query)["token"]

    patch app_password_reset_path, params: { token: token, password: "new-password" }

    expect(mail.to).to eq(["lulu@example.com"])
    expect(response.body).to include("Your password is changed")
    expect(User.attempt_login("lulu", "new-password")).to eq(user)
    patch app_password_reset_path, params: { token: token, password: "another-one" }
    expect(response.body).to include("expired or was already used")
    expect(User.attempt_login("lulu", "new-password")).to eq(user)
  end

  it "keeps the password when the new one is too short" do
    token = user.generate_token_for(:password_reset)

    patch app_password_reset_path, params: { token: token, password: "short" }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(User.attempt_login("lulu", "old-password")).to eq(user)
  end
end
