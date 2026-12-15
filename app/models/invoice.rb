# == Schema Information
#
# Table name: invoices
#
#  id         :bigint           not null, primary key
#  due_on     :date
#  issued_on  :date             not null
#  items      :jsonb            not null
#  notes      :text
#  number     :text             not null
#  recipient  :text
#  sender     :text
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  company_id :bigint           not null
#  user_id    :bigint           not null
#
class Invoice < ApplicationRecord
  TERMS = 15.days
  MONTHS = Date::MONTHNAMES.compact
  SHORT_MONTHS = Date::ABBR_MONTHNAMES.compact
  MONTH_YEAR = /\b(#{(MONTHS + SHORT_MONTHS).uniq.join("|")})\b(\.?,?\s+)(\d{4})\b/

  belongs_to :user
  belongs_to :company

  before_validation :renumber, if: :renumber?
  # Companies only come from invoices, so one left with none (a misspelled name
  # moved off, the last invoice deleted) goes rather than staying in the list.
  after_update { drop_empty_company(company_id_before_last_save) if saved_change_to_company_id? }
  after_destroy { drop_empty_company(company_id) }

  validates :number, :issued_on, presence: true

  # A new invoice follows on from an earlier one: the one given, or else the
  # company's last. It keeps the bill to, notes, lines and payment terms, is
  # dated today with the months named in it moved on by one, and is numbered as
  # the company's next. The sender is whoever the last invoice of all was from.
  def self.start_for(user, company: nil, from: nil)
    today = Date.current
    company = from.company if from
    latest = user.invoices.order(:created_at, :id).last
    last = from || (company&.persisted? ? company.invoices.order(:created_at, :id).last : nil)

    invoice = user.invoices.new(
      company:   company,
      issued_on: today,
      due_on:    today + (last&.terms || TERMS),
      sender:    latest&.sender,
      recipient: last&.recipient || company&.name,
      notes:     month_forward(last&.notes),
      items:     last ? last.next_items : [{ description: "", quantity: 1, rate: "" }],
    )
    invoice.number = invoice.auto_number
    invoice
  end

  # "through November 2026" becomes "through December 2026", keeping the name
  # written short when it was ("Nov 2026").
  def self.month_forward(text)
    return text if text.blank?

    text.gsub(MONTH_YEAR) {
      name, gap, year = Regexp.last_match.captures
      short = SHORT_MONTHS.include?(name) && MONTHS.exclude?(name)
      month = (short ? SHORT_MONTHS : MONTHS).index(name) + 1
      day = Date.new(year.to_i, month, 1).next_month
      "#{day.strftime(short ? "%b" : "%B")}#{gap}#{day.year}"
    }
  end

  # <year>-<company code>-<count>, as 2026-ABM-002. The count is that company's
  # invoices alone, settled by creation order, so a later invoice never
  # renumbers an earlier one.
  def auto_number(for_company=company, day=issued_on)
    return if for_company.nil?

    for_company.validate if for_company.new_record? && for_company.code.blank?
    count = 0
    if for_company.persisted?
      scope = for_company.invoices.where.not(id: id)
      scope = scope.where(created_at: ..created_at) if created_at
      count = scope.count
    end

    [day&.year, for_company.code, format("%03d", count + 1)].compact.join("-")
  end

  def terms
    (due_on - issued_on).days if due_on && issued_on
  end

  def next_items
    Array(items).map { |item|
      item = item.to_h.stringify_keys
      item.merge("description" => Invoice.month_forward(item["description"].to_s))
    }
  end

  def lines
    Array(items).map { |item|
      quantity = decimal(item["quantity"])
      rate = decimal(item["rate"])
      {
        description: item["description"].to_s,
        quantity:    quantity,
        rate:        rate,
        amount:      quantity * rate,
      }
    }
  end

  def total
    lines.sum { |line| line[:amount] }
  end

  # The first line of who it's from, for the page title and the PDF's name.
  def sender_name
    sender.to_s.lines.first.to_s.strip.presence
  end

  private

  # A blank number is filled in, and one still matching what the old company
  # and date would have made follows the new ones. A typed-in number stays.
  def renumber?
    return true if number.blank?

    moved = will_save_change_to_company_id? || company&.new_record?
    return false unless moved || will_save_change_to_issued_on?

    number == auto_number(Company.find_by(id: company_id_was), issued_on_was)
  end

  def renumber
    self.number = auto_number
  end

  def drop_empty_company(id)
    left = Company.find_by(id: id)
    left.destroy! if left&.invoices&.none?
  end

  def decimal(value)
    BigDecimal(value.to_s.delete(",$ ").presence || "0")
  rescue ArgumentError
    BigDecimal("0")
  end
end
