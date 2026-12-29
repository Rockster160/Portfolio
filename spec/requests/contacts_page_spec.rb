require "rails_helper"

RSpec.describe "Contacts page" do
  it "asks a browser that isn't signed in to sign in, rather than starting a guest account" do
    expect { get contacts_path }.not_to change(User, :count)

    expect(response).to redirect_to(login_path)
  end

  it "is linked from the calendar's settings, to open outside the app" do
    sign_in(create(:user))

    get manage_agenda_path

    link = response.parsed_body.at_css("a[data-open-outside]")
    expect(link["href"]).to end_with("/contacts")
    expect(link["target"]).to eq("_blank")
  end
end
