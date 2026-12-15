# The invoice as a letter-size PDF, laid out like the sheet on the page.
class InvoicePdf
  INK = "1F2933".freeze
  MUTED = "52606D".freeze
  LABEL = "7B8794".freeze
  RULE = "E4E7EB".freeze
  GAP = 16

  # Text is cleaned down to what Helvetica can draw (see clean), so Prawn's
  # warning about its limited character set says nothing new.
  Prawn::Fonts::AFM.hide_m17n_warning = true

  def initialize(invoice)
    @invoice = invoice
  end

  def render
    pdf = Prawn::Document.new(
      page_size: "LETTER",
      margin:    54,
      info:      {
        Title:  clean("Invoice #{@invoice.number}"),
        Author: clean(@invoice.sender_name),
      },
    )
    pdf.font("Helvetica", size: 10)
    pdf.fill_color(INK)

    head(pdf)
    bill_to(pdf)
    items(pdf)
    total(pdf)
    notes(pdf)
    pdf.render
  end

  private

  def head(pdf)
    top = pdf.cursor
    split = pdf.bounds.width * 0.55

    pdf.bounding_box([0, top], width: split) do
      pdf.text(clean(@invoice.sender_name), size: 14, style: :bold)
      pdf.move_down(3)
      block(pdf, @invoice.sender.to_s.lines.drop(1).join)
    end
    left_bottom = pdf.cursor

    pdf.bounding_box([split, top], width: pdf.bounds.width - split) do
      pdf.text("INVOICE", size: 24, align: :right, character_spacing: 3)
      pdf.move_down(8)
      meta(pdf)
    end

    pdf.move_cursor_to([left_bottom, pdf.cursor].min)
  end

  def meta(pdf)
    rows = [
      ["Number", @invoice.number],
      ["Issued", long_date(@invoice.issued_on)],
      (["Due", long_date(@invoice.due_on)] if @invoice.due_on),
    ].compact
    value_width = rows.map { |_label, value| pdf.width_of(clean(value), style: :bold) }.max
    width = pdf.bounds.width

    rows.each do |label, value|
      y = pdf.cursor
      label_width = width - value_width - 14
      pdf.text_box(label, at: [0, y], width: label_width, align: :right, color: LABEL)
      pdf.text_box(
        clean(value),
        at:    [width - value_width, y],
        width: value_width,
        align: :right,
        style: :bold,
      )
      pdf.move_down(15)
    end
  end

  def bill_to(pdf)
    pdf.move_down(30)
    label(pdf, "Bill to")
    block(pdf, @invoice.recipient)
  end

  def items(pdf)
    lines = @invoice.lines.reject { |line| line[:description].blank? && line[:amount].zero? }
    numbers = [45, 85, 85]
    description_width = pdf.bounds.width - numbers.sum - (GAP * numbers.size)
    columns = [description_width, *numbers]

    pdf.move_down(28)
    row(
      pdf,
      columns,
      ["DESCRIPTION", "QTY", "RATE", "AMOUNT"],
      size:              8,
      style:             :bold,
      color:             LABEL,
      character_spacing: 1,
    )
    pdf.move_down(16)
    rule(pdf, INK, 1.5)

    lines.each do |line|
      cells = [
        line[:description],
        format_quantity(line[:quantity]),
        currency(line[:rate]),
        currency(line[:amount]),
      ]
      height = pdf.height_of(clean(line[:description]), width: description_width)
      pdf.start_new_page if pdf.cursor < height + 40

      pdf.move_down(9)
      row(pdf, columns, cells)
      pdf.move_down(height + 9)
      rule(pdf, RULE, 0.75)
    end
  end

  def total(pdf)
    amount = currency(@invoice.total)
    pdf.start_new_page if pdf.cursor < 60
    pdf.move_down(16)

    y = pdf.cursor
    amount_width = pdf.width_of(amount, size: 18, style: :bold)
    label_right = pdf.bounds.width - amount_width - 18
    pdf.text_box(amount, at: [label_right + 18, y], width: amount_width, size: 18, style: :bold)
    pdf.text_box(
      "TOTAL DUE",
      at:                [0, y - 7],
      width:             label_right,
      align:             :right,
      size:              8,
      style:             :bold,
      color:             LABEL,
      character_spacing: 1,
    )
    pdf.move_down(24)
  end

  def notes(pdf)
    return if @invoice.notes.blank?

    pdf.move_down(36)
    label(pdf, "Notes")
    block(pdf, @invoice.notes)
  end

  # The cells of one table row side by side, numbers to the right.
  def row(pdf, columns, cells, **options)
    y = pdf.cursor
    x = 0

    cells.each_with_index do |cell, index|
      pdf.text_box(
        clean(cell),
        at:    [x, y],
        width: columns[index],
        align: index.zero? ? :left : :right,
        **options,
      )
      x += columns[index] + GAP
    end
  end

  def label(pdf, text)
    pdf.text(text.upcase, size: 8, style: :bold, color: LABEL, character_spacing: 1)
    pdf.move_down(4)
  end

  def block(pdf, text)
    shown = text.to_s.lines.map(&:strip).reject(&:blank?)
    shown.each do |line|
      pdf.text(clean(line), color: MUTED, leading: 2)
    end
  end

  def rule(pdf, color, width)
    pdf.stroke_color(color)
    pdf.line_width(width)
    pdf.stroke_horizontal_rule
  end

  def long_date(day)
    day&.strftime("%B %-d, %Y")
  end

  def currency(amount)
    ActiveSupport::NumberHelper.number_to_currency(amount)
  end

  def format_quantity(quantity)
    ActiveSupport::NumberHelper.number_to_rounded(
      quantity,
      precision:                 2,
      strip_insignificant_zeros: true,
    )
  end

  # The built-in Helvetica only has the Windows-1252 characters, so anything
  # beyond them (an emoji, say) prints as "?" instead of failing the download.
  def clean(text)
    printable = text.to_s.encode("Windows-1252", invalid: :replace, undef: :replace, replace: "?")
    printable.encode("UTF-8")
  end
end
