class InvoicesController < ApplicationController
  before_action :authorize_user
  before_action :set_invoice, only: [:show, :edit, :update, :destroy]

  def index
    @invoices = current_user.invoices.includes(:company).order(issued_on: :desc, id: :desc)
  end

  # Nothing is saved until Save. Given an invoice it starts as that one's next;
  # asked for as JSON with a company name, it answers with that company's next
  # invoice to fill the form with.
  def new
    from = current_user.invoices.find_by(id: params[:from]) if params[:from]
    company = Company.for_name(current_user, params[:company])
    @invoice = Invoice.start_for(current_user, company: company, from: from)

    respond_to do |format|
      format.html
      format.json {
        render json: {
          number:    @invoice.number,
          issued_on: @invoice.issued_on,
          due_on:    @invoice.due_on,
          recipient: @invoice.recipient,
          notes:     @invoice.notes,
          items:     @invoice.items,
          sheet:     render_sheet,
        }
      }
    end
  end

  # The sheet for what's on the New form, drawn without saving it.
  def preview
    @invoice = current_user.invoices.new(invoice_attributes)
    render json: { sheet: render_sheet }
  end

  def create
    @invoice = current_user.invoices.new(invoice_attributes)

    if @invoice.save
      render json: { url: edit_invoice_path(@invoice) }
    else
      refuse
    end
  end

  def show
    respond_to do |format|
      format.html { redirect_to edit_invoice_path(@invoice) }
      format.pdf {
        send_data(
          InvoicePdf.new(@invoice).render,
          filename:    "#{pdf_name}.pdf",
          type:        :pdf,
          disposition: :attachment,
        )
      }
    end
  end

  def edit; end

  # The editor saves as it's typed in, so the reply is the redrawn sheet and
  # the number, which can follow a change of company.
  def update
    if @invoice.update(invoice_attributes)
      render json: { number: @invoice.number, sheet: render_sheet }
    else
      refuse
    end
  end

  def destroy
    @invoice.destroy!
    redirect_to invoices_path
  end

  private

  def set_invoice
    @invoice = current_user.invoices.find(params[:id])
  end

  def refuse
    message = @invoice.errors.full_messages.to_sentence
    render json: { message: message }, status: :unprocessable_entity
  end

  def pdf_name
    ["Invoice #{@invoice.number}", @invoice.sender_name].compact.join(" - ")
  end

  def render_sheet
    render_to_string(partial: "invoices/sheet", formats: [:html])
  end

  # The company comes as a name: one already there is used, and a new name
  # makes a new company when the invoice is saved.
  def invoice_attributes
    attributes = params.expect(
      invoice: [
        :company,
        :number,
        :issued_on,
        :due_on,
        :sender,
        :recipient,
        :notes,
        { items: [[:description, :quantity, :rate]] },
      ],
    ).to_h

    name = attributes.delete(:company)
    attributes[:company] = Company.for_name(current_user, name) if name.present?
    attributes
  end
end
