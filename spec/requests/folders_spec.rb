require "rails_helper"

RSpec.describe "Folders and pages", type: :request do
  let(:user) { create(:user) }
  let(:password) { "password123" }
  let(:commands) { user.folders.create!(name: "Commands") }
  let(:slingshot) { user.folders.create!(name: "Slingshot", folder: commands) }

  before do
    user.update!(password: password, password_confirmation: password)
    post "/login", params: { user: { username: user.username, password: password } }
  end

  def search(query, within: nil)
    get "/folders/search.json", params: { q: query, within: within }.compact
    response.parsed_body["results"]
  end

  describe "search" do
    it "finds a page any number of folders down, with the folders it sits in" do
      deep = user.pages.create!(name: "Trigger Click to Call", folder: slingshot)

      hit = search("click to").sole
      expect(hit).to include(
        "type" => "page",
        "id"   => deep.id,
        "url"  => "/pages/#{deep.id}",
        "path" => "Commands / Slingshot",
      )
    end

    it "finds nested folders, and pages by what they say after the ones named for it" do
      user.pages.create!(name: "Notes", content: "remember the slingshot keys", folder: commands)
      user.pages.create!(name: "Slingshot setup", folder: slingshot)

      hits = search("slingshot")
      expect(hits.pluck("name")).to eq(["Slingshot", "Slingshot setup", "Notes"])
      expect(hits.last["snippet"]).to eq("remember the slingshot keys")
    end

    it "keeps a search inside a folder to what is under it" do
      user.pages.create!(name: "Mailer", folder: commands)
      user.pages.create!(name: "Mailer notes", folder: slingshot)
      user.pages.create!(name: "Mailer at the top")

      expect(search("mailer", within: slingshot.id).pluck("name")).to eq(["Mailer notes"])
      expect(search("mailer", within: commands.id).pluck("name")).to eq(["Mailer", "Mailer notes"])
    end

    it "never offers someone else's pages" do
      create(:page, name: "Mailer")

      expect(search("mailer")).to be_empty
    end
  end

  it "opens a folder with the page of the same name as its introduction" do
    user.pages.create!(name: "Commands", content: "Every command I keep", folder: commands)

    get "/folders/#{commands.id}"
    expect(response.body).to include("Every command I keep")
  end

  describe "a [arcana:ID] section" do
    let(:spell) { create(:spell, user: user, code: code) }
    let(:code) {
      <<~'ARCANA'
        params = Universal.params()::Hash
        name = params.get("name")::String
        content = String.new("**Spool** #{name}")::String
        result = Hash.new({
          r1 = Keyval.new("title", "Filaments")::Keyval
          r2 = Keyval.new("content", content)::Keyval
        })::Hash
        ret = Universal.return(result)::Hash
      ARCANA
    }

    it "comes back as the spell's content, rendered, with the params it was given" do
      get "/arcana/scrolls/#{spell.id}.json", params: { name: "PLA" }

      expect(response.parsed_body["title"]).to eq("Filaments")
      expect(response.parsed_body["html"]).to include("<strong>Spool</strong> PLA")
    end
  end
end
