# == Schema Information
#
# Table name: cast_logs
#
#  id             :bigint           not null, primary key
#  auth_type      :integer
#  finished_at    :datetime
#  invoked_scope  :string
#  started_at     :datetime
#  status         :integer          default("started")
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  auth_type_id   :integer
#  interaction_id :bigint
#  payload_id     :bigint
#  spell_id       :bigint
#  user_id        :bigint
#
class CastLog < ApplicationRecord
  belongs_to :user
  belongs_to :spell, optional: true
  belongs_to :payload, class_name: "CastLogPayload", optional: true, inverse_of: :cast_log
  # What set this run off. A dispelled run is one whose interaction is dispelled;
  # the row itself is never removed, so usage and billing stay whole.
  belongs_to :interaction, optional: true

  delegate :code, :ctx, :input_data, to: :payload, allow_nil: true

  scope :finished, -> { where.not(finished_at: nil) }
  scope :compactable, -> { where.not(payload_id: nil) }
  scope :with_duration, -> {
    where.not(finished_at: nil, started_at: nil)
      .select("*, AVG(EXTRACT(EPOCH FROM (finished_at - started_at)) * 1000) AS duration")
      .group(:id)
  }

  enum :auth_type, {
    guest:    1,  # + guest user id
    userpass: 2,  # + user id
    cast:     3,  # + user id
    api_key:  4,  # + api key id
    jwt:      5,  # + user id
    invoke:   6,  # + source spell id | nil means an internal invocation
    exec:     7,  # + source spell id
    prophecy: 8,  # nil - spell self-fired via its own prophecy schedule
    words:    9,  # nil - voice/text command processed via Incantation (always the owner)
    agenda:   10, # + agenda_item id - fired by an AgendaItem with kind=invocation
    familiar: 11, # + acting user id - the familiar cast it on that person's behalf.
                  #   Differs from the log's user_id whenever the spell was
                  #   shared: the spell runs as its owner, the actor is whoever
                  #   was talking to the familiar. See FamiliarActivity for the full audit.
    link:     12, # nil - RecordLinks::Propagator asked a question of its own
                  #   accord (which chore, who did it) rather than relaying
                  #   something the user did. Kept distinct from :invoke so a
                  #   summons the system invented is tellable from one a spell
                  #   asked for.
    webhook:  13, # nil - an unauthenticated POST to a webhook:public spell,
                  #   which checks the caller itself (see String.hmac).
  }

  enum :status, {
    started:   0,
    cancelled: 1,
    success:   2,
    failed:    3,
  }

  def self.average_duration(count)
    finished.order(:started_at).limit(count).map(&:duration).then { |a| a.sum.to_f / a.length }
  end

  # Usage/billing questions have to span both halves of the log: rows inside
  # CastLogArchiveWorker::RETENTION live here, everything older was moved to
  # cast_log_archives. Querying `cast_logs` alone silently under-reports, so
  # anything that bills or charts should come through here.
  UNION_SQL = <<~SQL.squish.freeze
    (SELECT user_id, spell_id, status, started_at FROM cast_logs
     UNION ALL
     SELECT user_id, spell_id, status, started_at FROM cast_log_archives)
  SQL

  BUCKET_UNITS = %w[hour day week month].freeze

  def self.usage_count(since:, until_at: Time.current, user: nil)
    where_sql, args = usage_conditions(since, until_at, user)
    sql = sanitize_sql_array(
      ["SELECT COUNT(*) FROM #{UNION_SQL} AS all_cast_logs WHERE #{where_sql}", *args],
    )

    connection.select_value(sql).to_i
  end

  # => [[bucket_time, count], ...] across the full retained history.
  def self.usage_over_time(since:, until_at: Time.current, user: nil, bucket: :day)
    unit = BUCKET_UNITS.include?(bucket.to_s) ? bucket.to_s : "day"
    where_sql, args = usage_conditions(since, until_at, user)
    sql = sanitize_sql_array(
      [
        "SELECT date_trunc(?, started_at) AS bucket, COUNT(*) " \
        "FROM #{UNION_SQL} AS all_cast_logs WHERE #{where_sql} GROUP BY 1 ORDER BY 1",
        unit,
        *args,
      ],
    )

    connection.select_rows(sql).map { |bucket_at, count| [bucket_at, count.to_i] }
  end

  def self.usage_conditions(since, until_at, user)
    conditions = ["started_at >= ?", "started_at < ?"]
    args = [since, until_at]

    if user.present?
      conditions << "user_id IN (?)"
      args << ::User.ids_of(user)
    end

    [conditions.join(" AND "), args]
  end
  private_class_method :usage_conditions

  def serialize
    super(except: [
      :id,
      :created_at,
      :updated_at,
      :spell_id,
      :user_id,
      :payload_id,
    ]).merge(
      (ctx || {}).deep_symbolize_keys.slice(:error, :output, :line),
    )
  end

  def error
    (ctx || {}).deep_symbolize_keys[:error]
  end

  def result
    (ctx || {}).deep_symbolize_keys[:return_val]
  end

  def output
    (ctx || {}).deep_symbolize_keys[:output]
  end

  def duration
    return unless finished_at?

    finished_at - started_at
  end

  def last_completion_time
    Time.use_zone(user.timezone) { finished_at&.to_fs(:compact_week_month_time_sec) }
  end

  def counterspelled?
    !!(ctx || {}).deep_symbolize_keys[:counterspell]
  end

  AUTH_RECORD_CLASSES = {
    guest:    "User",
    userpass: "User",
    cast:     "User",
    jwt:      "User",
    api_key:  "ApiKey",
    invoke:   "Spell",
    exec:     "Spell",
  }.freeze

  def auth_record
    return if auth_type_id.blank?

    AUTH_RECORD_CLASSES[auth_type&.to_sym]&.safe_constantize&.find_by(id: auth_type_id)
  end

  def auth_label
    return "unknown" if auth_type.blank? && auth_type_id.blank?

    klass = AUTH_RECORD_CLASSES[auth_type&.to_sym]
    label = klass.presence || auth_type
    auth_type_id.present? ? "#{label}##{auth_type_id}" : label.to_s
  end
end
