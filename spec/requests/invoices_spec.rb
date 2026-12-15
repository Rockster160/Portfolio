require "rails_helper"

RSpec.describe "Invoices", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone") }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

  let(:year) { Date.current.year }

  def company(name)
    Company.for_name(user, name).tap(&:save!)
  end

  def invoice_for(name, **attributes)
    user.invoices.create!(issued_on: Date.current, company: company(name), **attributes)
  end

  def form(**fields)
    { invoice: { issued_on: Date.current.to_s, items: [], **fields } }
  end

  it "opens a new invoice without saving anything" do
    invoice_for("Acme Co")

    expect {
      get new_invoice_path, headers: headers
    }.not_to change(Invoice, :count)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Search or add a company")
  end

  it "fills in a picked company's next invoice, dated today, with its months moved on",
    :aggregate_failures do
    Timecop.freeze(Time.zone.local(2026, 12, 15, 12)) do
      invoice_for(
        "Agent Boost Marketing",
        issued_on: Date.new(2026, 11, 24),
        due_on:    Date.new(2026, 12, 9),
        recipient: "Agent Boost Marketing\nLehi",
        notes:     "Direct deposit",
        items:     [{ description: "Development, through November 2026", quantity: "1", rate: "10000" }],
      )
      invoice_for("Globex", recipient: "Globex\nSpringfield", notes: "Check")

      get new_invoice_path(format: :json, company: "agent boost marketing"), headers: headers

      reply = response.parsed_body
      expect(reply["number"]).to eq("2026-ABM-002")
      expect(reply["issued_on"]).to eq("2026-12-15")
      expect(reply["due_on"]).to eq("2026-12-30")
      expect(reply["recipient"]).to eq("Agent Boost Marketing\nLehi")
      expect(reply["notes"]).to eq("Direct deposit")
      expect(reply["items"].first["description"]).to eq("Development, through December 2026")
      expect(reply["sheet"]).to include("$10,000.00")
    end
  end

  it "starts a new company fresh, numbered as its first, without saving it", :aggregate_failures do
    invoice_for("Acme Co", notes: "Acme only")

    get new_invoice_path(format: :json, company: "Initech"), headers: headers

    reply = response.parsed_body
    expect(reply["number"]).to eq("#{year}-INI-001")
    expect(reply["recipient"]).to eq("Initech")
    expect(reply["notes"]).to be_blank
    expect(user.companies.pluck(:name)).to eq(["Acme Co"])
  end

  it "makes the next invoice from an earlier one, keeping its lines", :aggregate_failures do
    first = invoice_for(
      "Acme Co",
      sender: "Pat Doe",
      items:  [{ description: "Retainer for Jan 2026", quantity: "2", rate: "500" }],
    )
    invoice_for("Acme Co", items: [{ description: "Something else", quantity: "1", rate: "5" }])

    get new_invoice_path(from: first.id), headers: headers

    expect(response.body).to include("Retainer for Feb 2026")
    expect(response.body).to include("#{year}-AC-003")
    expect(response.body).to include("value=\"Acme Co\"")
    expect(user.invoices.count).to eq(2)
  end

  it "draws a preview of the New form without saving it" do
    expect {
      post preview_invoices_path, params: form(
        company:   "Initech",
        recipient: "Initech\nAustin",
        items:     [{ description: "Build", quantity: "2", rate: "1,250" }],
      ), headers: headers, as: :json
    }.not_to change(Company, :count)

    expect(response.parsed_body["sheet"]).to include("$2,500.00")
    expect(user.invoices.count).to eq(0)
  end

  it "saves a new company along with its first invoice", :aggregate_failures do
    post invoices_path, params: form(company: "Initech", number: "", recipient: "Initech"), headers: headers, as: :json

    invoice = user.invoices.sole
    expect(response.parsed_body["url"]).to eq(edit_invoice_path(invoice))
    expect(invoice.company.name).to eq("Initech")
    expect(invoice.number).to eq("#{year}-INI-001")
  end

  it "adds to a company already there instead of making a second one" do
    invoice_for("Acme Co")

    post invoices_path, params: form(company: "acme co"), headers: headers, as: :json

    expect(user.companies.count).to eq(1)
    expect(user.invoices.order(:id).last.number).to eq("#{year}-AC-002")
  end

  it "won't save an invoice without a company" do
    post invoices_path, params: form(company: ""), headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(Invoice.count).to eq(0)
  end

  it "counts each company on its own and keeps companies with the same initials apart" do
    numbers = ["Acme Co", "Apex Co", "Acme Co", "Globex"].map { |name| invoice_for(name).number }

    expect(numbers).to eq(["#{year}-AC-001", "#{year}-AC2-001", "#{year}-AC-002", "#{year}-GLO-001"])
  end

  it "follows a change of company, keeps a number typed over it, and drops a company left empty",
    :aggregate_failures do
    invoice_for("Acme Co")
    moved = invoice_for("Acme Co")
    typed = invoice_for("Acme Co", number: "CUSTOM-9")
    stray = invoice_for("Initek")

    patch invoice_path(moved), params: { invoice: { company: "Globex" } }, headers: headers, as: :json
    typed.update!(company: company("Globex"))
    patch invoice_path(stray), params: { invoice: { company: "Globex" } }, headers: headers, as: :json

    expect(moved.reload.number).to eq("#{year}-GLO-001")
    expect(typed.reload.number).to eq("CUSTOM-9")
    expect(user.companies.pluck(:name)).to contain_exactly("Acme Co", "Globex")
  end

  it "saves edits and answers with the redrawn sheet", :aggregate_failures do
    invoice = invoice_for("Acme Co", number: "A-1")

    patch invoice_path(invoice), params: {
      invoice: {
        recipient: "Acme Co\nAttn: Billing",
        items:     [
          { description: "Build", quantity: "2", rate: "1,250" },
          { description: "", quantity: "1", rate: "" },
        ],
      },
    }, headers: headers, as: :json

    expect(response).to have_http_status(:ok)
    expect(invoice.reload.total).to eq(2500)
    sheet = response.parsed_body["sheet"]
    expect(sheet).to include("Acme Co<br>Attn: Billing")
    expect(sheet).to include("$2,500.00")
    expect(sheet.scan("<tr>").size).to eq(2)
  end

  it "fills a cleared number back in" do
    invoice = invoice_for("Acme Co", number: "CUSTOM-9")

    patch invoice_path(invoice), params: { invoice: { number: "" } }, headers: headers, as: :json

    expect(response.parsed_body["number"]).to eq("#{year}-AC-001")
  end

  it "downloads the invoice as a PDF", :aggregate_failures do
    invoice = invoice_for(
      "Acme Co",
      number: "2026-AC-001",
      sender: "Pat Doe\n1 Main St",
      items:  [{ description: "Build – phase one 🚀", quantity: "1", rate: "100" }],
    )

    get invoice_path(invoice, format: :pdf), headers: headers

    expect(response.media_type).to eq("application/pdf")
    expect(response.headers["Content-Disposition"]).to include("attachment")
    expect(response.headers["Content-Disposition"]).to include("Invoice 2026-AC-001 - Pat Doe.pdf")
    expect(response.body).to start_with("%PDF")
  end

  it "never shows another person's invoice" do
    other = User.create!(username: "someone_else", password: "password", password_confirmation: "password")
    other_company = other.companies.create!(name: "Secret Co")
    invoice = other.invoices.create!(number: "B-1", issued_on: Date.current, company: other_company)

    get invoice_path(invoice, format: :pdf), headers: headers

    expect(response).to have_http_status(:redirect)
    expect(response.body).not_to include("B-1")
  end
end
