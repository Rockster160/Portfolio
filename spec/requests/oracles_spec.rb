require "rails_helper"

RSpec.describe "Oracles and ciphers", type: :request do
  let(:user) { create(:user) }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  it "renders the oracle list, new, and edit pages" do
    oracle = user.oracles.create!(name: "Calories", instructions: "Estimate calories.")

    get arcana_oracles_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Calories")

    get new_arcana_oracle_path
    expect(response).to have_http_status(:ok)

    get edit_arcana_oracle_path(oracle)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Estimate calories.")
  end

  it "creates, updates, and deletes an oracle" do
    post arcana_oracles_path, params: { oracle: { name: "Summarize", instructions: "Be short." } }
    oracle = user.oracles.named("summarize")
    expect(oracle.instructions).to eq("Be short.")

    patch arcana_oracle_path(oracle), params: { oracle: { instructions: "Be shorter." } }
    expect(oracle.reload.instructions).to eq("Be shorter.")

    delete arcana_oracle_path(oracle)
    expect(user.oracles.count).to eq(0)
  end

  it "refuses a second oracle with the same name in any case" do
    user.oracles.create!(name: "Calories", instructions: "x")

    post arcana_oracles_path, params: { oracle: { name: "calories", instructions: "y" } }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(user.oracles.count).to eq(1)
  end

  it "saves a cipher, replaces it by name, and never shows more than its last four characters" do
    post arcana_ciphers_path, params: { name: "OpenAI", secret: " sk-secret-abcd1234 " }
    post arcana_ciphers_path, params: { name: "openai", secret: "sk-secret-wxyz9876" }

    expect(user.ciphers.count).to eq(1)
    expect(user.ciphers.named("OpenAI").value).to eq("sk-secret-wxyz9876")

    get arcana_ciphers_path
    expect(response.body).to include("OpenAI", "…9876")
    expect(response.body).not_to include("sk-secret")

    delete arcana_cipher_path(user.ciphers.first)
    expect(user.ciphers.count).to eq(0)
  end

  it "renames a cipher and rolls its value only when a new one is given" do
    cipher = user.ciphers.create!(name: "OpenAI", value: "sk-secret-abcd1234")

    get edit_arcana_cipher_path(cipher)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("OpenAI", "…1234")
    expect(response.body).not_to include("sk-secret")

    patch arcana_cipher_path(cipher), params: { name: "OpenAI Work", secret: " " }
    expect(cipher.reload.name).to eq("OpenAI Work")
    expect(cipher.value).to eq("sk-secret-abcd1234")

    patch arcana_cipher_path(cipher), params: { name: "OpenAI Work", secret: " sk-secret-wxyz9876 " }
    expect(cipher.reload.value).to eq("sk-secret-wxyz9876")
  end

  it "refuses to rename a cipher onto another one's name" do
    user.ciphers.create!(name: "OpenAI", value: "x")
    cipher = user.ciphers.create!(name: "Slack", value: "y")

    patch arcana_cipher_path(cipher), params: { name: "openai", secret: "" }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(cipher.reload.name).to eq("Slack")
  end

  it "keeps password managers off the cipher form" do
    get arcana_ciphers_path

    page = Nokogiri::HTML(response.body)
    [page.at_css("input[name=name]"), page.at_css("input[name=secret]")].each { |input|
      expect(input["data-1p-ignore"]).to eq("true")
      expect(input["autocomplete"]).to eq("off")
    }
    expect(page.at_css("input[name=secret]")["type"]).to eq("text")
    expect(page.at_css("input[name=secret]")["class"]).to eq("text-security")
    expect(page.css("input[type=password]")).to be_empty
  end

  it "keeps a cipher's value out of the request log" do
    cipher = user.ciphers.create!(name: "OpenAI", value: "x")
    log_filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

    [arcana_ciphers_path, edit_arcana_cipher_path(cipher)].each { |path|
      get path
      field = Nokogiri::HTML(response.body).at_css("input.text-security")["name"]

      expect(log_filter.filter(field => "sk-secret-abcd1234")[field]).to eq("[FILTERED]")
    }
  end

  it "only reaches the signed-in user's own records" do
    other = create(:user)
    oracle = other.oracles.create!(name: "Theirs", instructions: "x")
    cipher = other.ciphers.create!(name: "Theirs", value: "x")

    get edit_arcana_oracle_path(oracle)
    expect(response).to have_http_status(:redirect)

    get edit_arcana_cipher_path(cipher)
    expect(response).to have_http_status(:redirect)

    patch arcana_cipher_path(cipher), params: { name: "Mine", secret: "y" }
    delete arcana_cipher_path(cipher)
    expect(cipher.reload.name).to eq("Theirs")
  end
end
