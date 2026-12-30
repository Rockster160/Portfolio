require "rails_helper"

RSpec.describe "GET /up" do
  it "answers without a session on every host, which is how a deploy knows a copy is ready" do
    ["127.0.0.1:3142", "ardesian.com", "familiar.ardesian.com"].each do |name|
      host! name
      get "/up"

      expect(response).to have_http_status(:ok)
    end
  end
end
