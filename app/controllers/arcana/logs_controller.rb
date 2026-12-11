class Arcana::LogsController < ApplicationController
  before_action :authorize_user
  skip_before_action :verify_authenticity_token

  def index
    @cast_logs = current_user.cast_logs.includes(:spell)

    @cast_logs = @cast_logs.where(spell_id: params[:spell_id]) if params[:spell_id].present?
    @spell = current_user.accessible_spells.find(params[:spell_id]) if params[:spell_id].present?

    @cast_logs = filter_cast_logs(@cast_logs) if params[:status].present?
    @cast_logs = @cast_logs.order(started_at: :desc).page(params[:page]).per(50)
  end

  WINDOW_OPTIONS = {
    "1h"  => { duration: 1.hour,    bucket_seconds: 60,   label: "Last hour" },
    "6h"  => { duration: 6.hours,   bucket_seconds: 300,  label: "Last 6 hours" },
    "24h" => { duration: 24.hours,  bucket_seconds: 900,  label: "Last 24 hours" },
    "7d"  => { duration: 7.days,    bucket_seconds: 3600, label: "Last 7 days" },
  }.freeze

  def dashboard
    @window_key = WINDOW_OPTIONS.key?(params[:window]) ? params[:window] : "1h"
    window = WINDOW_OPTIONS[@window_key]
    @window_label = window[:label]
    @bucket_seconds = window[:bucket_seconds]
    @since = Time.current - window[:duration]
    @rapid_threshold = (params[:rapid_threshold].presence || 10).to_i

    @admin = current_user.admin?
    @view_scope = (@admin && params[:scope] == "all") ? :all : :mine

    if params[:spell_id].present?
      @spell = @view_scope == :all ? Spell.find(params[:spell_id]) : current_user.accessible_spells.find(params[:spell_id])
    end

    scope = CastLog.where(started_at: @since..)
    scope = scope.where(user_id: current_user.id) if @view_scope == :mine
    scope = scope.where(spell_id: @spell.id) if @spell

    @total_count = scope.count

    failed_id = CastLog.statuses[:failed]

    if @spell
      @status_breakdown = scope.group(:status).count.transform_keys { |k| CastLog.statuses[k] || k }
      @auth_breakdown = scope.group(:auth_type).count.transform_keys { |k| CastLog.auth_types[k] || k }
      @scope_breakdown = scope.group(:invoked_scope).count
      @avg_duration = scope.where.not(finished_at: nil).pick(
        Arel.sql("AVG(EXTRACT(EPOCH FROM (finished_at - started_at)))"),
      )&.to_f
      @top_offenders = []
      @spell_lookup = { @spell.id => @spell }
    else
      @top_offenders = scope.group(:spell_id).select(
        "spell_id",
        "COUNT(*) AS cast_log_count",
        "SUM(CASE WHEN status = #{failed_id} THEN 1 ELSE 0 END) AS failed_count",
        "AVG(CASE WHEN finished_at IS NOT NULL THEN EXTRACT(EPOCH FROM (finished_at - started_at)) END) AS avg_duration",
        "MAX(started_at) AS last_started_at",
      ).order(cast_log_count: :desc).limit(25).to_a

      spell_ids = @top_offenders.map(&:spell_id).compact
      @spell_lookup = Spell.where(id: spell_ids).index_by(&:id)
    end

    user_filter_sql = @view_scope == :mine ? "user_id = ? AND" : ""
    user_filter_args = @view_scope == :mine ? [current_user.id] : []
    spell_filter_sql = @spell ? "AND spell_id = ?" : ""
    spell_filter_args = @spell ? [@spell.id] : []

    @histogram = ActiveRecord::Base.connection.exec_query(
      ActiveRecord::Base.sanitize_sql_array([
        <<~SQL.squish,
          SELECT to_timestamp(floor(extract(epoch from started_at) / ?) * ?) AS bucket,
                 status,
                 COUNT(*) AS count
          FROM cast_logs
          WHERE #{user_filter_sql} started_at >= ? #{spell_filter_sql}
          GROUP BY bucket, status
          ORDER BY bucket
        SQL
        @bucket_seconds,
        @bucket_seconds,
        *user_filter_args,
        @since,
        *spell_filter_args,
      ]),
    ).to_a

    @rapid_fire = ActiveRecord::Base.connection.exec_query(
      ActiveRecord::Base.sanitize_sql_array([
        <<~SQL.squish,
          SELECT spell_id,
                 COUNT(*) AS rapid_count,
                 MIN(gap) AS min_gap,
                 percentile_cont(0.5) WITHIN GROUP (ORDER BY gap) AS median_gap,
                 MAX(started_at) AS last_started_at
          FROM (
            SELECT spell_id,
                   started_at,
                   EXTRACT(EPOCH FROM (started_at - LAG(started_at) OVER (PARTITION BY spell_id ORDER BY started_at))) AS gap
            FROM cast_logs
            WHERE #{user_filter_sql} started_at >= ? AND spell_id IS NOT NULL #{spell_filter_sql}
          ) sub
          WHERE gap IS NOT NULL AND gap < ?
          GROUP BY spell_id
          ORDER BY rapid_count DESC, min_gap ASC
          LIMIT 25
        SQL
        *user_filter_args,
        @since,
        *spell_filter_args,
        @rapid_threshold,
      ]),
    ).to_a

    rapid_spell_ids = @rapid_fire.pluck("spell_id").compact - @spell_lookup.keys
    @spell_lookup.merge!(Spell.where(id: rapid_spell_ids).index_by(&:id)) if rapid_spell_ids.any?

    if @view_scope == :all
      owner_ids = @spell_lookup.values.map(&:user_id).uniq
      @user_lookup = User.where(id: owner_ids).index_by(&:id)
    else
      @user_lookup = {}
    end
  end

  def show
    @cast_log = find_cast_log(params[:id])
    # @spell = @cast_log.spell
    field = params[:field]

    case field
    when "code"
      content = @cast_log.code
      render json: { content: content, compacted: content.nil?, type: "code" }
    when "ctx"
      ctx = @cast_log.ctx || {}
      render json: {
        compacted:     ctx.nil?,
        type:          "ctx",
        line:          ctx["line"],
        state:         ctx["state"],
        time_start:    ctx["time_start"] ? format_timestamp(ctx["time_start"]) : nil,
        time_complete: ctx["time_complete"] ? format_timestamp(ctx["time_complete"]) : nil,
        return_val:    ctx["return_val"],
        output:        ctx["output"],
        error:         ctx["error"],
        error_line:    ctx["error_line"],
        other:         ctx.except("line", "state", "time_start", "time_complete", "return_val", "output", "error", "error_line"),
      }
    when "input_data"
      data = @cast_log.input_data
      if data.is_a?(String)
        # String invocation data (e.g., "gid://Portfolio/ActionEvent/39275")
        render json: { content: data, compacted: false, empty: data.blank?, type: "input_data", format: "string" }
      else
        data ||= {}
        # Check if it's the default empty state
        is_empty = data == { "match_list" => [], "named_captures" => {} } ||
          data == { match_list: [], named_captures: {} } ||
          data.blank?
        render json: { content: is_empty ? nil : JSON.pretty_generate(data), compacted: data.nil?, empty: is_empty, type: "input_data", format: "json" }
      end
    else
      head :bad_request
    end
  end

  def replay
    @cast_log = find_cast_log(params[:id])

    if @cast_log.code.blank?
      flash[:alert] = "Cannot replay: this log's data has been compacted"
      return redirect_back(fallback_location: arcana_logs_path)
    end

    spell = @cast_log.spell
    run_as_user = spell&.user_id == current_user.id ? current_user : (spell&.user || current_user)
    code = @cast_log.code
    input_data = @cast_log.input_data || {}

    ::Arcana::Casting.async_call(run_as_user, code, input_data, spell: spell, auth: :cast, auth_id: current_user.id)

    flash[:notice] = "Cast again"
    redirect_back(fallback_location: spell ? arcana_spell_logs_path(spell) : arcana_logs_path)
  end

  private

  def find_cast_log(id)
    current_user.cast_logs.find(id)
  end

  def filter_cast_logs(cast_logs)
    statuses = params[:status].split(",").map(&:strip)
    cast_logs.where(status: statuses)
  end

  def format_timestamp(ts)
    return nil unless ts

    time = if ts.is_a?(Numeric)
      Time.zone.at(ts / 1000.0)
    else
      Time.zone.parse(ts.to_s)
    end
    time.in_time_zone(current_user.timezone).strftime("%a %b %d, %Y at %I:%M:%S %p %Z")
  rescue StandardError
    ts.to_s
  end
end
