# == Schema Information
#
# Table name: mail_deliveries
#
#  id             :bigint           not null, primary key
#  bcc_addresses  :string           default([]), not null, is an Array
#  body_kept      :boolean          default(TRUE), not null
#  cc_addresses   :string           default([]), not null, is an Array
#  delivered_at   :datetime
#  error_class    :string
#  error_message  :text
#  events         :jsonb            not null
#  failed_at      :datetime
#  from_address   :string
#  kind           :string           not null
#  recipients     :jsonb            not null
#  record_type    :string
#  sent_at        :datetime
#  smtp_reply     :text
#  state          :integer          default("sending"), not null
#  subject        :string
#  to_addresses   :string           default([]), not null, is an Array
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  message_id     :string
#  record_id      :bigint
#  ses_message_id :string
#  user_id        :bigint
#

# One attempt at sending one email, and everything heard about it since.
#
# A row is written the moment the mailer hands the message over and is settled
# by the SMTP answer: `sent` once Amazon has taken it, `failed` when it refused
# or nothing answered. What happens after that arrives from Amazon as delivery
# reports (MailDeliveries::SesEvent): delivered, delayed, bounced, rejected, or
# marked as spam. A retry is a new attempt, so a job that tried four times
# leaves four rows.
#
# `user` is the account the mail went out for: whoever composed it, answered
# the invite, shared the calendar, or asked for the reset. `record` is what it
# was about, so a share or an invite can say what became of its mail.
class MailDelivery < ApplicationRecord
  belongs_to :user, optional: true
  belongs_to :record, polymorphic: true, optional: true

  has_one_attached :raw, service: :s3_emails, dependent: :purge_later

  enum :state, {
    sending:    0,
    sent:       1,
    failed:     2,
    delayed:    3,
    delivered:  4,
    bounced:    5,
    rejected:   6,
    complained: 7,
  }

  # Reports can arrive in any order, and a late "delayed" must not undo a
  # "delivered", nor a delivery hide a bounce or a spam report for another
  # recipient. The row shows the furthest any report has taken it.
  RANK = {
    sending:    0,
    sent:       1,
    delayed:    2,
    delivered:  3,
    failed:     4,
    rejected:   4,
    bounced:    5,
    complained: 6,
  }.freeze

  LABELS = {
    sending:    "Sending",
    sent:       "Sent",
    failed:     "Didn't send",
    delayed:    "Delayed",
    delivered:  "Delivered",
    bounced:    "Bounced",
    rejected:   "Rejected",
    complained: "Marked as spam",
  }.freeze

  # The ones somebody should look at.
  TROUBLE = %i[failed delayed bounced rejected complained].freeze

  KIND_LABELS = {
    compose:         "Email",
    calendar_invite: "Calendar welcome",
    calendar_reply:  "Invite answer",
    password_reset:  "Password reset",
  }.freeze

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  scope :troubled, -> { where(state: TROUBLE) }
  # Words in the subject, or part of any address it went from or to.
  scope :matching, ->(text) {
    like = "%#{sanitize_sql_like(text.to_s.squish)}%"
    where(
      "mail_deliveries.subject ILIKE :like OR mail_deliveries.from_address ILIKE :like OR " \
      "array_to_string(mail_deliveries.to_addresses || mail_deliveries.cc_addresses || " \
      "mail_deliveries.bcc_addresses, ' ') ILIKE :like",
      like: like,
    )
  }

  def self.label_for(state)
    LABELS.fetch(state.to_sym, state.to_s.humanize)
  end

  def label
    self.class.label_for(state)
  end

  def kind_label
    KIND_LABELS.fetch(kind.to_sym, kind.to_s.humanize)
  end

  def trouble?
    TROUBLE.include?(state.to_sym)
  end

  def addresses
    to_addresses + cc_addresses + bcc_addresses
  end

  # The copy filed in the mailbox, for the mail that keeps one (a composed
  # email, an invite answer). Joined on the Message-ID both carry.
  def email
    return if user.nil? || message_id.blank?

    user.emails.find_by(mail_id: message_id)
  end

  # Writes what happened, then moves the row on if it got further than it was.
  # `recipients` are the addresses the report was about; none means all of them.
  # `ref` is the report's own id: the same report arriving twice is written once.
  # Locked, because Amazon sends its reports for one mail at the same moment.
  def record!(state, at: Time.current, detail: nil, recipients: [], ref: nil)
    state = state.to_sym
    at = at.presence || Time.current
    about = Array(recipients).map { |address| address.to_s.downcase }
    with_lock {
      event = {
        "state"  => state.to_s,
        "at"     => at.iso8601(3),
        "detail" => detail.presence,
        "to"     => about.presence,
        "ref"    => ref.presence,
      }.compact
      next if ref.present? && events.any? { |seen| same_report?(seen, event) }

      self.events = events + [event]
      (about.presence || addresses.map(&:downcase)).each { |address| reach(address, state, at, detail) }
      self.state = state if RANK.fetch(state) >= RANK.fetch(self.state.to_sym)
      self.delivered_at ||= at if state == :delivered
      save!
    }
    self
  end

  private

  def same_report?(seen, event)
    seen.except("at", "detail") == event.except("at", "detail")
  end

  # How far each recipient's copy got, by the same ranking as the row.
  def reach(address, state, at, detail)
    now = recipients[address]
    return if now && RANK.fetch(now["state"].to_sym, 0) > RANK.fetch(state)

    reached = { "state" => state.to_s, "at" => at.iso8601(3), "detail" => detail.presence }.compact
    self.recipients = recipients.merge(address => reached)
  end
end
