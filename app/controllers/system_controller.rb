class SystemController < ApplicationController
  before_action :require_me

  # Familiar spend timestamps are UTC; spend is bucketed by local calendar day so a
  # late-night turn lands on the day it felt like, not the next UTC one.
  SPEND_ZONE = "America/Denver".freeze
  # A window of 1 means "last 24 hours, hour by hour"; the rest are rolling day windows.
  SPEND_WINDOWS = [1, 7, 30, 90].freeze
  SPEND_DEFAULT_DAYS = 30
  ERROR_STATUSES = %i[open resolved ignored].freeze
  TRANSACTION_PAGE = 100
  LORE_PAGE = 200
  MAIL_PAGE = 100
  # A `timestamp` term in the search, with its comparison operator. Longest
  # operators first, or `>=` would match as `>` and leave a stray `=` behind.
  # A negated term (`-timestamp:`) deliberately does not match: it names dates
  # to exclude, which is not a range and has no place in a from/to picker.
  TIMESTAMP_TERM = /(?:\A|\s)timestamp(>=|<=|>|<|::|:)(\S+)/i
  # A search value: quoted where it has to be, because half the category names
  # are two words and `category:eat out` parses as `category:eat` plus a stray
  # bare word.
  SEARCH_VALUE = /(?:"[^"]*"|'[^']*'|[^\s)]+)/
  # Dark-theme palette, assigned to users by spend rank.
  SPEND_PALETTE = %w[
    #5DADE2 #58D68D #F5B041 #AF7AC5 #EC7063 #48C9B0 #F7DC6F #5499C7
  ].freeze

  def index; end

  # A read-only gallery: every companion, every expression it can wear, and the
  # four mood axes + reach that decide when the picker reaches for it. The view
  # reads Familiar::Faces and Familiar::Themes directly, so there is nothing to keep
  # in step here.
  def expressions; end

  def gpt_spending
    @windows = SPEND_WINDOWS
    @days = params[:days].to_i
    @days = SPEND_DEFAULT_DAYS unless SPEND_WINDOWS.include?(@days)
    @hourly = @days == 1

    scope, grouped, @buckets, @labels, calls = @hourly ? hourly_spend : daily_spend
    @calls_per_bucket = @buckets.map { |bucket| calls[bucket] || 0 }

    @user_totals = grouped.each_with_object(Hash.new(0)) { |((_bucket, user_id), micros), totals|
      totals[user_id] += micros
    }.sort_by { |_user_id, micros| -micros }
    @user_ids = @user_totals.map(&:first)
    @users = User.where(id: @user_ids).index_by(&:id)

    @colors = @user_ids.each_with_index.to_h { |user_id, i| [user_id, SPEND_PALETTE[i % SPEND_PALETTE.length]] }
    @datasets = @user_ids.map { |user_id|
      {
        label: @users[user_id]&.first_name || "User ##{user_id}",
        color: @colors[user_id],
        data:  @buckets.map { |bucket| (grouped[[bucket, user_id]] || 0) / Familiar::Oracle::Pricing::MICROS_PER_DOLLAR.to_f },
      }
    }
    @total_micros = grouped.values.sum
    @call_count = scope.count

    divisor = @hourly ? 24 : @days
    @avg_micros = divisor.positive? ? @total_micros / divisor : 0
    @total_label = @hourly ? "Total, last 24h" : "Total, last #{@days} days"
    @avg_label = @hourly ? "Per hour (avg)" : "Per day (avg)"
  end

  # Accounts and recent transactions from SimpleFIN. `kind` and
  # `friendly_name` are set here because nothing else can set them — SimpleFIN
  # reports no account type, and until a checking account is designated the
  # dashboard has no balance to show.
  def banking
    @accounts = ::BankAccount.order(:kind, :name)
    @unclassified = @accounts.select(&:unknown?)
    @dashboard_cents = ::SimpleFin::DashboardCache.balance_cents
    @dashboard_available = ::SimpleFin::DashboardCache.available_cents
    # What the dashboard actually publishes: available, carried forward over
    # everything that has happened since the bank worked that figure out.
    @dashboard_projected = ::SimpleFin::DashboardCache.projected_cents
    # Rows recent enough to belong in that projection that name no account, so
    # nothing could add them to one. Named on the page rather than silently
    # left out of the total.
    @unattributed = ::SimpleFin::DashboardCache.unattributed_unsettled.to_a
    # Which account is holding the figure back, so the page names it rather
    # than reporting a cause that may not be the real one.
    @dashboard_missing = ::SimpleFin::DashboardCache.missing_balance
    @stray_categories = ::TransactionCategory.unknown_in_use
    # Collapsed the same way the listing is, so the count matches the rows the
    # `category:none` link it points at will actually show.
    @uncategorized_count = ::BankTransaction.without_transfer_mirror.uncategorized.count
    @backfill = ::SimpleFin::Backfill.progress

    @query = params[:q].to_s.strip
    # Built after @query, because each one is that query with this account
    # swapped in.
    @account_filters = account_filters
    # Collapsed before anything counts it, so the result count, the pagination
    # and the bulk button all agree with the rows actually on screen.
    scope = filtered_transactions.without_transfer_mirror

    # Totals and the chart run on money that actually moved. A self-transfer is
    # the same money seen twice — counting it inflates BOTH spend and income by
    # the same amount, so a card payoff reads as if the purchase happened
    # twice — and a voided charge never happened at all.
    untransferred = scope.real_money
    real = untransferred.not_voided
    @spend_cents = real.spending.sum(:amount_cents)
    @income_cents = real.income.sum(:amount_cents)
    @result_count = scope.count
    # Counted separately so each says what it is. Rolling them together would
    # report a cancelled charge as a transfer, which is a different fact about
    # a different row.
    @transfer_count = @result_count - untransferred.count
    @voided_count = untransferred.count - real.count
    @category_totals = category_totals(real)

    # The bucket is a way of LOOKING at the results, so it rides as its own
    # param. The dates are a filter, so they live in the query itself — read
    # out of it here to fill the pickers, written back into it by them.
    @bucket = ::BankChart::BUCKETS.detect { |unit| unit.to_s == params[:bucket].to_s }
    @bucket ||= ::BankChart::DEFAULT_BUCKET
    @date_from, @date_to = query_dates
    @chart_data = ::BankChart.new(
      real,
      bucket:     @bucket,
      from:       @date_from,
      to:         @date_to,
      base_query: chart_base_query,
      user:       current_user,
    ).call
    @balance_keys = ::BankChart.balance_keys(current_user)
    @balance_stale = balance_stale_text(@balance_keys)
    @legend = legend_entries(real)

    listing = scope.includes(:bank_account, :action_event, transfer_counterpart: :bank_account)
    listing = listing.recent_first
    @transactions = listing.page(params[:page]).per(TRANSACTION_PAGE)
  end

  # The reading keys the banking chart's balance line reads, saved as they're
  # typed. Answers with the line redrawn for the buckets on screen, so the
  # chart changes in place.
  def update_balance_keys
    keys = params[:balance_keys].to_s.split(/[\s,]+/).compact_blank
    bad = keys.reject { |key| ::ReadingKey.valid_key?(key) }
    if bad.any?
      message = "Not a reading key: #{bad.join(", ")}"
      return render(json: { message: message }, status: :unprocessable_entity)
    end

    current_user.crystals.dig_set(::BankChart::BALANCE_CACHE, :balance_keys, keys)
    starts = Array(params[:starts]).map { |ms| ::Time.zone.at(ms.to_i / 1000) }
    render json: {
      balance_keys: keys.join(", "),
      balance:      ::BankChart.balance_at(current_user, keys, starts),
      stale:        balance_stale_text(keys),
    }
  end

  # Folds a downloaded statement CSV in, for an institution SimpleFIN cannot
  # reach. Redirects rather than answering JSON: an import writes hundreds of
  # rows and changes every total on the page, so re-rendering it is the honest
  # response — there is no small in-place update that would be true.
  #
  # The account is picked or named on the form. Naming a new one creates it
  # `unknown`, which keeps it out of the dashboard figure until it is
  # classified — an upload must never silently move the headline number.
  def import_statement
    file = params[:file]
    return redirect_to(system_banking_path, alert: "Choose a CSV to import.") if file.blank?

    account = import_account
    if account.nil?
      return redirect_to(system_banking_path, alert: "Choose an account, or name a new one.")
    end

    result = ::BankStatementImporter.call(
      file,
      account:    account,
      mapping:    loose_hash(params[:mapping]),
      categories: loose_hash(params[:categories]),
      source:     params[:source],
      filename:   file.original_filename,
    )
    redirect_to(system_banking_path, notice: import_notice(result))
  rescue ::BankStatementImporter::MissingMapping => e
    redirect_to(system_banking_path, alert: e.message)
  end

  # Reads an uploaded file WITHOUT writing anything, so the upload screen can
  # draw a mapping form from the file's real columns. Answered as JSON because
  # the drawer fills itself in on the client the moment a file is chosen —
  # a round trip to a separate page would lose the file selection.
  #
  # The file is uploaded twice, once here and once on submit. That is the price
  # of holding no server-side state between the two steps, and for a statement
  # export it is a few hundred kilobytes.
  def inspect_statement
    file = params[:file]
    return render(json: { error: "Choose a CSV to import." }, status: :bad_request) if file.blank?

    render(json: ::BankStatementImporter.inspect_file(
      file, filename: file.original_filename
    ).merge(
      fields:     ::BankStatementImporter::FIELD_LABELS,
      required:   ::BankStatementImporter::REQUIRED,
      vocabulary: ::TransactionCategory::ALL,
    ))
  rescue ::CSV::MalformedCSVError => e
    render(json: { error: "That file will not parse as CSV: #{e.message}" }, status: :bad_request)
  end

  # One field, answered as JSON, exactly as a transaction row is. The accounts
  # edit in place, so a redirect would throw the whole page away to rename one
  # thing.
  def update_bank_account
    account = ::BankAccount.find(params[:id])
    changed = {}

    if params.key?(:friendly_name)
      account.update!(friendly_name: params[:friendly_name].to_s.strip.presence)
      # Blank means "no chosen name", and the row shows the placeholder rather
      # than echoing the institution name it already prints underneath.
      changed[:friendly_name] = account.friendly_name.to_s
      changed[:display_name] = account.display_name
    end

    if params.key?(:kind)
      kind = params[:kind].to_s
      # `update!` on an unknown enum value raises ArgumentError, which is a 500
      # and unparseable to the row's error handler. Answer it as a rejection.
      unless ::BankAccount.kinds.key?(kind)
        return render(
          json:   { error: "#{kind} is not an account kind." },
          status: :unprocessable_entity,
        )
      end

      account.update!(kind: kind)
      # The headline balance follows whichever account is currently checking,
      # so re-publish whenever a kind changes.
      ::SimpleFin::DashboardCache.refresh!
      # The Spending cell's top bar is that same figure.
      ::SpendingHealth.refresh!
      changed[:kind] = account.kind
    end

    render(json: changed)
  end

  # One row, one field, answered as JSON so the row updates in place. A full
  # reload after every category pick would throw away scroll position on a
  # hundred-row table.
  def update_transaction
    transaction = ::BankTransaction.find(params[:id])
    changed = {}

    if params.key?(:category)
      unless transaction.apply_category(params[:category])
        return render(json: { error: category_error(transaction) }, status: :unprocessable_entity)
      end

      changed[:category] = transaction.category
      changed[:color] = ::TransactionCategory.color(transaction.category)
    end

    if params.key?(:memo)
      transaction.update!(memo: params[:memo].to_s.strip.presence)
      changed[:memo] = transaction.display_memo
      changed[:from_event] = transaction.memo_from_event?
      # An Amazon charge's memo IS the name on the delivery board — one name,
      # last writer owns it — so typing here renames the row the charge paid
      # for. No-op for every other row, and for a charge whose delivery has
      # already been cleared off the board. See SimpleFin::AmazonNote.
      changed[:renamed_delivery] = ::SimpleFin::AmazonNote.rename!(transaction, transaction.memo)
    end

    # Marking a charge cancelled changes what the balance is projected to be,
    # so the published figure has to be rebuilt — otherwise the row greys out
    # on this page while the dashboard goes on counting it.
    if params.key?(:voided)
      transaction.voided = params[:voided]
      transaction.save!
      ::SimpleFin::DashboardCache.refresh!
      # A cancelled charge is money not spent, so it leaves the spending bars
      # too — otherwise they keep counting it until the next purchase lands.
      ::SpendingHealth.refresh!
      changed[:voided] = transaction.voided?
    end

    render(json: changed)
  end

  # Applies one category across a checkbox selection, or across every row the
  # current search matched — which is the point of the search syntax being
  # here at all.
  def bulk_update_transactions
    category = ::TransactionCategory.cast(params[:category])
    if category.nil?
      return redirect_to(system_banking_path(q: params[:q]), alert: "Unknown category.")
    end

    @query = params[:q].to_s.strip
    scope = (
      if params[:apply_to_search].present?
        # The same collapse the listing applies, so "all N matching" touches
        # the N the button counted.
        filtered_transactions.without_transfer_mirror
      else
        ::BankTransaction.where(id: Array.wrap(params[:transaction_ids]))
      end
    )

    updated = 0
    # No ActionEventNotifier here on purpose: it invokes :event once per
    # event, and a bulk recategorise of a whole search would stampede every
    # lookout and spell attuned to one. ActionEventNotifier exists so
    # bulk paths can opt out — this is one.
    scope.includes(:action_event).find_each { |transaction|
      updated += 1 if transaction.apply_category(category)
    }

    notice = "Categorised #{updated} as #{::TransactionCategory.label(category)}."
    redirect_to(system_banking_path(q: params[:q].presence), notice: notice)
  end

  # Everything a companion is holding about somebody, in one table.
  #
  # Deliberately NOT in the Familiar app. The familiar's own surface is for talking to; curating
  # what it has kept — deleting lore that landed wrong, dropping a severity
  # that reads too high, disarming a check-in — is administration, and putting
  # it in the chat would mean a companion that keeps offering to manage itself.
  # Dropped and done rows are kept deliberately — a companion's own judgement has
  # to be reversible — but they are not what this page is for. Written as a real
  # clause rather than a hidden default so it shows in the bar, and clearing it
  # is the same gesture as clearing anything else.
  DEFAULT_LORE_QUERY = "(status:active OR status:deferred)".freeze

  def lore
    @kinds    = Lore.kinds.keys
    @statuses = Lore.statuses.keys
    @query    = params.key?(:q) ? params[:q].to_s.strip : DEFAULT_LORE_QUERY

    scope = Lore.includes(:user, :notes)
    scope = scope.query(@query) if @query.present?

    @total = scope.count
    @lore = scope.order(Arel.sql("severity DESC, COALESCE(last_touched_at, created_at) DESC")).limit(LORE_PAGE)
    @users = User.where(id: Lore.distinct.pluck(:user_id)).index_by(&:id)
    @all_tags = Lore.pluck(:tags).flatten.compact.map(&:to_s).tally.sort_by { |t, n| [-n, t] }.first(30)

    @kind_filters     = lore_filters(:kind, @kinds)
    @status_filters   = lore_filters(:status, @statuses)
    @who_filters      = lore_filters(:who, @users.each_value.map(&:first_name))
    @tag_filters      = lore_filters(:tag, @all_tags.map(&:first))

    render :lore
  end

  # One field at a time, answered as JSON so a row edits in place.
  def update_lore
    entry  = Lore.find(params[:id])
    changed = {}

    if params.key?(:severity)
      entry.severity = params[:severity].to_i.clamp(Lore::SEVERITY_RANGE.min, Lore::SEVERITY_RANGE.max)
      changed[:severity] = entry.severity
    end

    if params.key?(:priority)
      entry.priority = params[:priority].to_i
      changed[:priority] = entry.priority
    end

    if params.key?(:content)
      entry.content = params[:content].to_s.strip.first(Lore::MAX_CONTENT)
      changed[:content] = entry.content
    end

    if params.key?(:tags)
      entry.tag_list = params[:tags].to_s.split(",")
      changed[:tags] = entry.tag_list
    end

    if params.key?(:kind) && Lore.kinds.key?(params[:kind].to_s)
      entry.kind = params[:kind].to_s
      changed[:kind] = entry.kind
    end

    # Dropping is what makes a companion's own judgement reversible, so putting
    # a row back has to be as cheap as taking it off.
    if params.key?(:status) && Lore.statuses.key?(params[:status].to_s)
      entry.status = params[:status].to_s
      changed[:status] = entry.status
    end

    # Disarming a check-in is the single most likely reason to open this page at
    # all, so it gets to be a plain field rather than a separate action.
    if params.key?(:check_in_at)
      entry.check_in_at = params[:check_in_at].presence && Time.zone.parse(params[:check_in_at])
      changed[:check_in_at] = entry.check_in_at&.iso8601
    end

    return render(json: { error: entry.errors.full_messages.to_sentence }, status: :unprocessable_entity) unless entry.save

    # A time set by hand is asked at that time, so it needs its job like any other.
    FamiliarCheckInWorker.perform_at(entry.check_in_at, entry.id) if entry.saved_change_to_check_in_at? && entry.check_in_at

    render(json: changed)
  end

  def destroy_lore
    Lore.find(params[:id]).destroy!
    redirect_to(lore_filter_path, notice: "Deleted.")
  end

  # What the companions were asked for and couldn't do. Open ones first, since
  # they're the only ones with anything to decide.
  def feature_requests
    @requests = FeatureRequest.includes(:user, :conversation, :feature_builds).order(
      Arel.sql("CASE status WHEN 0 THEN 0 WHEN 1 THEN 1 ELSE 2 END, created_at DESC"),
    )
    @counts = FeatureRequest.group(:status).count
    @live = FeatureBuilder.sessions.select { |session| session["build_id"] }.index_by { |session| session["build_id"].to_i }

    # Read is read. Landing on the page is what clears the blip, so it can't
    # sit there counting things already looked at.
    FeatureRequest.where(seen_at: nil).update_all(seen_at: Time.current)
  end

  def update_feature_request
    request = FeatureRequest.find(params[:id])
    status  = params[:status].to_s
    return head(:unprocessable_entity) unless FeatureRequest.statuses.key?(status)

    request.update!(status: status)
    render json: { id: request.id, status: request.status, open: FeatureRequest.status_open.count }
  end

  # Hands a request to a Feature Builder, with whatever notes were added to it.
  def build_feature_request
    feature_request = FeatureRequest.find(params[:id])
    build = FeatureBuilder.start_from_request!(
      feature_request,
      user:                  current_user,
      notes:                 params[:notes],
      attachment_signed_ids: Array(params[:attachment_signed_ids]).map(&:to_s),
    )
    notice = build ? "Starting a Feature Builder for #{build.full_title}." : "That one can't be built right now."
    redirect_to system_feature_requests_path(anchor: "fr-#{feature_request.id}"), notice: notice
  end

  # Claude on the Mac Mini: what is working on Portfolio there right now, as
  # the Mini last reported it, and every `/feature` build with its links.
  def claude
    @sessions = FeatureBuilder.sessions
    @builds = FeatureBuild.where(user: current_user).newest.limit(30).to_a
    ids = @sessions.pluck("conversation_id").compact.map(&:to_i)
    @conversations = Conversation.where(id: ids).index_by(&:id)
    @live = @sessions.select { |session| session["build_id"] }.index_by { |session| session["build_id"].to_i }
    @pending = FeatureBuilder.pending(current_user)
    @queue = MergeQueue.builds(current_user).to_a
    @deploying = MergeQueue.deploying(current_user).order(:finished_at).to_a
    @to_pull = FeatureBuild.to_pull.where(user: current_user).order(:finished_at).to_a
  end

  # Pulled by hand, or somewhere the laptop's git hook doesn't run.
  def pulled_claude
    build = FeatureBuild.to_pull.where(user: current_user).find(params[:id])
    FeatureBuilder.pulled!(build.repo, [build.merge_sha])
    redirect_to system_claude_path(anchor: "to-pull")
  end

  # Approving, holding and reordering the merge queue.
  def update_queue
    build = FeatureBuild.where(user: current_user).find(params[:id])
    act = params[:act].to_s.to_sym
    case act
    when *MergeQueue::MOVES then MergeQueue.move!(build, act)
    when :approve then MergeQueue.approve!(build)
    when :unapprove then MergeQueue.unapprove!(build)
    when :hold then MergeQueue.hold!(build, true)
    when :release then MergeQueue.hold!(build, false)
    else return head(:bad_request)
    end
    redirect_to system_claude_path(anchor: "merge-queue")
  end

  # Opens the standing questions session on the Mini in the Claude app,
  # starting it first when it isn't running.
  def claude_questions
    result = MacAgent.questions_session
    return redirect_to(result[:url], allow_other_host: true) if result[:url]

    notice = (
      case result[:failure]
      when :unreachable
        "The Mini didn't answer. Is it awake and is its Mac agent running?"
      when :outdated
        "The Mac agent on the Mini is running older code that doesn't know this button. Restart it."
      else
        reason = result[:error].presence || "it didn't say why"
        "Claude didn't come up on the Mini: #{reason}"
      end
    )
    redirect_to system_claude_path, notice: notice
  end

  # Where the owner is sent when Claude on the Mini loses its sign-in.
  def claude_sign_in; end

  SIGN_IN_STEPS = %i[start code].freeze

  # One step of that sign-in, for the page's script.
  def claude_sign_in_step
    step = params[:step].to_s.to_sym
    return head(:bad_request) unless SIGN_IN_STEPS.include?(step)

    result = MacAgent.sign_in(step, code: params[:code].presence)
    render json: result, status: result[:error] ? :unprocessable_entity : :ok
  end

  def production_scripts
    @scripts = current_user.production_scripts.newest.includes(:feature_build).limit(100)
  end

  def production_script
    @script = current_user.production_scripts.find(params[:id])
  end

  # Written by hand. It needs the commit that's running now unless another is
  # given, so approving it runs it straight away.
  def new_production_script
    @script = current_user.production_scripts.new(commit_sha: ProductionScripts.deployed_revision)
  end

  def create_production_script
    @script = ProductionScripts.create!(
      user:       current_user,
      title:      params[:title].to_s,
      code:       params[:code].to_s.gsub("\r\n", "\n"),
      commit_sha: params[:commit_sha].to_s.strip.presence || ProductionScripts.deployed_revision,
      edited_by:  :owner,
    )
    redirect_to system_production_script_path(@script), notice: "Saved. It runs once you approve it."
  rescue ActiveRecord::RecordInvalid => e
    @script = e.record
    flash.now[:alert] = e.record.errors.full_messages.to_sentence
    render :new_production_script, status: :unprocessable_entity
  end

  # Any edit, the owner's included, takes the approval away: what runs is only
  # ever what was approved after the last change.
  def update_production_script
    script = current_user.production_scripts.find(params[:id])
    code = params[:code].to_s.gsub("\r\n", "\n")
    ProductionScripts.edit!(script, code: code, title: params[:title].presence, edited_by: :owner)
    redirect_to system_production_script_path(script), notice: "Saved. It needs approving again."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to system_production_script_path(script), alert: e.record.errors.full_messages.to_sentence
  end

  def approve_production_script
    script = ProductionScripts.approve!(current_user.production_scripts.find(params[:id]), by: current_user)
    notice = (
      if ProductionScripts.deployed?(script.commit_sha)
        "Approved. It's running now."
      else
        "Approved. It runs once #{script.short_sha} is deployed."
      end
    )
    redirect_to system_production_script_path(script), notice: notice
  rescue ArgumentError => e
    redirect_to system_production_script_path(params[:id]), alert: e.message
  end

  def skip_production_script
    script = current_user.production_scripts.find(params[:id])
    ProductionScripts.skip!(script)
    redirect_to system_production_script_path(script), notice: "Skipped. It won't run."
  rescue ArgumentError => e
    redirect_to system_production_script_path(params[:id]), alert: e.message
  end

  def restore_production_script
    script = current_user.production_scripts.find(params[:id])
    ProductionScripts.restore!(script)
    redirect_to system_production_script_path(script), notice: "Back to waiting on approval."
  end

  # Closes a build's session on the Mini. Its worktree, branch and Claude
  # session are kept, and PR feedback resumes it.
  def stop_claude
    build = FeatureBuild.where(user: current_user).find(params[:id])
    notice = (
      if MacAgent.builder(:stop, build_id: build.id)
        build.update!(status: :stopped)
        "Stopped #{build.full_title}."
      else
        "The Mini didn't answer, so #{build.full_title} is still running."
      end
    )
    redirect_to system_claude_path, notice: notice
  end

  # Gives up on a build: its session, PR, worktree and branch all go.
  def cancel_claude
    build = FeatureBuild.where(user: current_user).find(params[:id])
    notice = (
      if FeatureBuilder.cancel!(build)
        "Canceled #{build.full_title}."
      else
        "The Mini didn't answer, so #{build.full_title} wasn't canceled."
      end
    )
    redirect_to system_claude_path, notice: notice
  end

  # Every failure the app reported, grouped so a loop reads as one line, with
  # the occurrences one tap away.
  #
  # Grouped is the default because the question is almost never "what happened
  # at 3:04" - it is "what is going wrong, how often, and since when". Newest
  # first, so what is happening now is at the top. The filters are the ways that
  # question narrows: what has been decided about it, a section, a person, and
  # whether anything ever announced it. Ignored failures are listed with the
  # rest; ignoring one only keeps it quiet.
  def errors
    @hours = params[:hours].to_i
    @hours = ErrorReport::DEFAULT_WINDOW unless ErrorReport::WINDOWS.include?(@hours)
    @windows = ErrorReport::WINDOWS
    @span = (@hours.hours.ago..Time.current)

    scope = ErrorReport.where(created_at: @span)
    scope = scope.for_section(params[:section]) if params[:section].present?
    scope = scope.for_class(params[:error_class]) if params[:error_class].present?
    scope = scope.for_user(params[:user_id]) if params[:user_id].present?
    scope = scope.never_announced if params[:unannounced].present?
    scope = scope.like(params[:fingerprint]) if params[:fingerprint].present?
    scope = scope.with_status(params[:status]) if ERROR_STATUSES.include?(params[:status]&.to_sym)
    scope = scope.for_layer(params[:layer]) if ErrorReport::LAYERS.include?(params[:layer]&.to_sym)
    scope = scope.for_tag(params[:tag]) if ErrorReport::TAGS.include?(params[:tag]&.to_sym)
    scope = scope.for_environment(params[:environment]) if params[:environment].present?

    @total = scope.count
    @groups = ErrorReport.digest(@span, limit: ErrorReport::PAGE, scope: scope, by: :recent)
    @statuses = ErrorStatus.for(@groups.pluck(:fingerprint))
    @users = User.where(id: @groups.filter_map { |row| row[:user_id] }).index_by(&:id)
    # One occurrence of each, so a group opens straight onto the newest row.
    @sections = ErrorReport.where(created_at: @span).distinct.pluck(:section).sort
    @environments = ErrorReport.where(created_at: @span).distinct.pluck(:environment).compact.sort
  end

  # Every email the app has sent, newest first, with what became of it.
  def mail_deliveries
    @filter = params[:state].to_s.presence_in(["trouble", *MailDelivery.states.keys]) || "all"
    @query = params[:q].to_s.squish
    scope = MailDelivery.newest_first.includes(:user)
    scope = scope.troubled if @filter == "trouble"
    scope = scope.where(state: @filter) if MailDelivery.states.key?(@filter)
    scope = scope.matching(@query) if @query.present?
    scope = scope.where(id: ...params[:before].to_i) if params[:before].present?
    @deliveries = scope.limit(MAIL_PAGE + 1).to_a
    @older = @deliveries.pop if @deliveries.length > MAIL_PAGE
  end

  def mail_delivery
    @delivery = MailDelivery.find(params[:id])
    @email = @delivery.email
    @body = MailDeliveries::Body.text(@delivery)
  end

  def error
    @error = ErrorReport.find(params[:id])
    siblings = ErrorReport.like(@error.fingerprint).where.not(id: @error.id)
    @others = siblings.recent.limit(20)
    # So a held-back repeat reads as held back rather than as something nobody
    # was ever told about.
    @announced_at = siblings.where.not(channel: nil).maximum(:created_at)
    @status = ErrorStatus.find_by(fingerprint: @error.fingerprint)
  end

  # Of the failure, not the occurrence: every row sharing the fingerprint, and
  # every one still to come. Back to wherever it was pressed from.
  def update_error_status
    error = ErrorReport.find(params[:id])
    status = params[:status]&.to_sym
    return head(:unprocessable_entity) unless ERROR_STATUSES.include?(status)

    ErrorStatus.set!(error.fingerprint, status, user: current_user)
    redirect_back(fallback_location: system_error_path(id: error.id))
  end

  def connections
    @pool_stat = load_pool_stat
    @db_connections = load_db_connections
    @db_summary = @db_connections.group_by { |row| row["state"] || "unknown" }.transform_values(&:count)
    @ws_connections = load_ws_connections
    @ws_worker_pid = Process.pid
  end

  private

  def balance_stale_text(keys)
    since = ::BankChart.balance_stale_since(current_user, keys)
    "No readings since #{since.in_time_zone(current_user.timezone).strftime("%b %-d")}" if since
  end

  # Filters as they were, so an edit doesn't dump you back at the top of an
  # unfiltered list.
  def lore_filter_path
    system_lore_path(q: params[:q])
  end

  # One chip per option: the query with that term added, or taken back out if
  # it's already in there. Same shape the banking page uses for its accounts.
  def lore_filters(field, options)
    picked = selected_values(field)

    options.map { |option|
      {
        value:  option,
        query:  toggled_query(field, option, options),
        active: picked.include?(option.to_s.downcase),
      }
    }
  end

  # One `field:value` term, negated or not.
  def field_term(field)
    /(?:NOT\s+|-)?#{field}:#{SEARCH_VALUE}/i
  end

  # The query with this field's clause taken out, in either shape this page
  # writes: a lone `field:value`, or `(field:a OR field:b)` once several are
  # picked. Taken out WHOLE — removing the terms and leaving the parentheses and
  # the ORs behind would not parse.
  def without_clause(field, query=@query)
    term = field_term(field)

    stripped = query.gsub(/\(\s*#{term}(?:\s+OR\s+#{term})*\s*\)/i, " ")
    stripped.gsub(/(?:\A|\s)#{term}/i, " ").squish
  end

  # The search minus the three things a click on a chart segment sets for
  # itself — which category, which side, which bucket — so the click narrows
  # whatever else was typed rather than replacing it.
  def chart_base_query
    query = without_clause(:direction, without_clause(:category))
    query.gsub(TIMESTAMP_TERM, " ").squish
  end

  # What is currently picked for this field. Reads through an opening paren so
  # the OR form is seen, and not through a `-`, because a negated term names
  # something to EXCLUDE and is not a selection.
  def selected_values(field)
    pattern = /(?:\A|[\s(])#{field}:(?:"([^"]*)"|'([^']*)'|([^\s)]+))/i

    @query.scan(pattern).map { |quoted, single, bare| (quoted || single || bare).to_s.downcase }
  end

  # The query with `value` added to this field's selection, or taken out of it
  # if it is already in — everything picked ORed together, and whatever else was
  # typed left where it is. Clicking the same thing twice undoes itself.
  #
  # `options` is what the page is currently offering, in the order it offers it,
  # and the result is intersected with it: a value no longer on screen cannot be
  # clicked off, so carrying it forward would strand the filter.
  def toggled_query(field, value, options)
    picked = selected_values(field)
    wanted = (
      picked.include?(value.to_s.downcase) ? picked - [value.to_s.downcase] : picked + [value.to_s.downcase]
    )
    ordered = options.select { |option| wanted.include?(option.to_s.downcase) }

    [without_clause(field), clause_for(field, ordered)].compact_blank.join(" ")
  end

  def clause_for(field, values)
    terms = values.map { |value| "#{field}:#{value.to_s.match?(/\s/) ? value.to_s.inspect : value}" }
    return nil if terms.empty?
    return terms.first if terms.one?

    "(#{terms.join(" OR ")})"
  end

  # Clicking accounts builds an OR of them, so the listing can be scoped to two
  # cards at once, and clicking one already picked drops it.
  #
  # Keyed by last four rather than by name: it is the only thing an account can
  # be matched on that cannot also match another account, and a name the search
  # would find two of would silently widen the filter. An account without one
  # gets no filter at all rather than a guess — see the missing-over-wrong rule.
  # The account an upload lands in: one already on the page, or a new one named
  # on the form. Nil when neither was given, which the action reports rather
  # than inventing a destination for several hundred rows.
  #
  # A new account is created with a name only. `kind` stays `unknown` so it is
  # excluded from the dashboard figure until classified, and `simplefin_id`
  # stays nil because no Bridge account corresponds to it — both columns are
  # nullable for exactly this case.
  def import_account
    existing = params[:bank_account_id].presence
    return ::BankAccount.find_by(id: existing) if existing

    name = params[:new_account_name].to_s.strip
    return nil if name.blank?

    ::BankAccount.find_or_create_by!(name: name) { |account|
      account.last4 = ::BankAccount.last4_from(name)
    }
  end

  # Says what actually happened to the file, in the terms that matter for a
  # surface whose whole point is that you can upload the same export twice:
  # `created` is new history, `updated` is rows that were already here.
  # The import mapping and its category table, as a plain hash.
  #
  # `permit` cannot enumerate these: the category keys are the institution's
  # own labels, which are whatever that bank happens to call things, and the
  # mapping's values are the file's column names. Unpermitted is safe here
  # because the importer treats both as untrusted — the mapping is sliced to
  # its known fields and every column name is checked against the file's real
  # headers, and every category target goes through TransactionCategory.cast.
  # Nothing reaches a model attribute by name.
  def loose_hash(value)
    return {} if value.blank?

    value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h.to_h : value.to_h
  end

  def import_notice(result)
    parts = ["#{result.created} new", "#{result.updated} already present"]
    parts << "#{result.skipped} skipped" if result.skipped.positive?
    notice = "Imported #{result.rows} rows from #{result.source}: #{parts.join(", ")}."
    # Where they went, when it is not all one place. A file spread across
    # accounts should say so — otherwise the only way to find out is to search.
    if result.accounts.size > 1
      spread = result.accounts.map { |name, count| "#{count} to #{name}" }
      notice = "#{notice} (#{spread.join(", ")})"
    end
    # Named, not swallowed. A row the importer could not read is the thing you
    # most need told about, and the count alone would not say which.
    return notice if result.errors.blank?

    "#{notice} #{result.errors.first(3).join(" ")}"
  end

  def account_filters
    options = @accounts.filter_map(&:last4)
    picked = selected_values(:account)

    @accounts.to_h { |account|
      next [account.id, nil] if account.last4.blank?

      [account.id, {
        value:  account.last4,
        query:  toggled_query(:account, account.last4, options),
        active: picked.include?(account.last4.downcase),
      }]
    }
  end

  # The chart's legend, which is also its category picker. It lists everything
  # the REST of the search allows rather than only what is on the chart —
  # otherwise picking one category removes every other one from the legend and
  # there is nothing left to click.
  #
  # Totals come from that same wider set, so they hold still as you pick: each
  # one says what that category is worth in this date range and payee filter,
  # which is the number you are choosing between.
  def legend_entries(real)
    totals = legend_scope(real).group(:category).sum(:amount_cents)
    ordered = totals.sort_by { |_category, cents| -cents.abs }
    # `none` is what the search calls an uncategorized row, so it is selectable
    # like any other value.
    options = ordered.map { |category, _cents| category.presence || "none" }
    picked = selected_values(:category)

    ordered.map { |category, cents|
      value = category.presence || "none"
      {
        label:  category.present? ? ::TransactionCategory.label(category) : "(none)",
        color:  ::TransactionCategory.color(category),
        cents:  cents,
        value:  value,
        active: picked.include?(value.downcase),
        query:  toggled_query(:category, value, options),
      }
    }
  end

  # Only re-runs the search when the query actually names a category. With no
  # category term the results ARE the wider set, and asking twice for the same
  # rows is the most expensive thing on the page.
  def legend_scope(real)
    return real unless @query.match?(/(?:\A|[\s(])(?:NOT\s+|-)?category:/i)

    rest = without_clause(:category)
    scope = (rest.blank? ? ::BankTransaction.all : ::BankTransaction.query(rest))
    scope.without_transfer_mirror.countable
  rescue ::StandardError
    # The search box already reports a query it cannot parse; the legend does
    # not need to report it a second time.
    real
  end

  # The from/to the search is already asking for, as whole days, so the pickers
  # show the range that is actually in force rather than an empty pair beside a
  # query that plainly has dates in it.
  #
  # Reported INCLUSIVELY, which is what a date picker means: `timestamp>2026-07-01`
  # begins on the 2nd, so that is the date shown. The parser answers with the
  # edge of the unit the operator lands on, and the second of slack is what
  # turns that edge back into the first day actually matched.
  def query_dates
    from = nil
    to = nil

    @query.scan(TIMESTAMP_TERM) { |operator, value|
      if operator.start_with?(">")
        at = boundary(value, operator == ">" ? :> : :>=)
        from = (operator == ">" ? at + 1.second : at) if at
      elsif operator.start_with?("<")
        at = boundary(value, operator == "<" ? :< : :<=)
        to = (operator == "<" ? at - 1.second : at) if at
      else
        # A bare `timestamp:2026-07` names a whole unit, so it sets both ends.
        span = date_span(value)
        next if span.nil?

        from = span.first
        to = span.last
      end
    }

    [from&.to_date, to&.to_date]
  end

  # Nil rather than a guess. The pickers describe the range the search is
  # actually applying, and a term that names no readable date applies none — so
  # there is nothing to show, and a typo in the box must not take the page down
  # on its way to saying so.
  def date_span(value)
    span = ::BankTransaction.parse_date(value, range: true)
    span.is_a?(::Range) ? span : nil
  rescue ::BankTransaction::UnreadableDate
    nil
  end

  def boundary(value, operator)
    parsed = ::BankTransaction.parse_date(value, operator: operator)
    parsed.acts_like?(:time) ? parsed : nil
  rescue ::BankTransaction::UnreadableDate
    nil
  end

  # Every row can hold a category now, so the only way this fails is a value
  # outside the vocabulary.
  def category_error(_transaction)
    "#{params[:category]} is not one of the #{::TransactionCategory::ALL.size} categories."
  end

  # A malformed query is a typo, not a 500. Surfaces the parser's own message
  # and shows nothing, rather than silently falling back to every row — which
  # would read as "your filter matched everything".
  def filtered_transactions
    return ::BankTransaction.all if @query.blank?

    scope = ::BankTransaction.query(@query)
    # What the pipeline could not do anything with. A term it cannot read now
    # narrows to nothing rather than quietly disappearing, which is the right
    # answer but an invisible one — an empty page and no idea why. Copied out
    # here because the next `.query` on this page resets them.
    @search_notes = ::BankTransaction.search_notes.dup
    scope
  rescue ::StandardError => e
    @search_error = e.message
    ::BankTransaction.none
  end

  # Spending only. Income and refunds in the same bars would net categories
  # against each other and make a bar mean two different things.
  #
  # Reads the column rather than joining action_events, which is the point of
  # the column existing: the join silently dropped every row without an alert
  # behind it, so the chart described only the part of your spending that
  # happened to arrive by email.
  def category_totals(scope)
    totals = scope.spending.group(:category).sum(:amount_cents)
    totals.filter_map { |category, cents|
      next if category.blank?

      [category, cents.abs]
    }.sort_by { |_category, cents| -cents }
  end

  # ActiveRecord's own view of THIS process's pool: how many connections are
  # checked out (busy) vs waiting threads blocked for one. `waiting` climbing
  # above zero is the direct precursor to ConnectionTimeoutError — something
  # pg_stat_activity can't show, since a connection held by Ruby during a
  # non-DB call (e.g. a Mac round-trip) reads as `idle` there while still
  # being `busy` here.
  def load_pool_stat
    ActiveRecord::Base.connection_pool.stat
  rescue StandardError => e
    Rails.logger.warn("[/system/connections] pool stat failed: #{e.message}")
    {}
  end

  def require_me
    head :not_found unless current_user&.me?
  end

  # Each returns [scope, grouped_by_[bucket, user_id], buckets, labels, calls_by_bucket].

  def daily_spend
    tz = ActiveSupport::TimeZone[SPEND_ZONE]
    start_date = tz.today - (@days - 1)
    scope = FamiliarUsage.where(created_at: start_date.in_time_zone(tz).beginning_of_day..)
    grouped = scope.group(spend_day_sql, :user_id).sum(:cost_micros)
    calls = scope.group(spend_day_sql).count
    buckets = (start_date..tz.today).to_a
    [scope, grouped, buckets, buckets.map { |d| d.strftime("%b %-d") }, calls]
  end

  def hourly_spend
    tz = ActiveSupport::TimeZone[SPEND_ZONE]
    end_hour = tz.now.beginning_of_hour
    start_hour = end_hour - 23.hours
    scope = FamiliarUsage.where(created_at: start_hour..)
    grouped = scope.group(spend_hour_sql, :user_id).sum(:cost_micros)
    grouped = grouped.transform_keys { |(hour, user_id)| [hour.to_i, user_id] }
    calls = scope.group(spend_hour_sql).count.transform_keys(&:to_i)
    # Chronological hour-of-day for each of the last 24 hourly slots; each hour
    # appears exactly once across a 24-hour window, so it doubles as the group key.
    buckets = (0..23).map { |i| (start_hour + i.hours).hour }
    [scope, grouped, buckets, buckets.map { |h| Time.zone.local(2000, 1, 1, h).strftime("%-l %p") }, calls]
  end

  # created_at is `timestamp without time zone` holding UTC, so re-anchor it to
  # UTC before converting to the local zone, then bucket in that zone.
  def spend_day_sql
    Arel.sql("(created_at AT TIME ZONE 'UTC' AT TIME ZONE '#{SPEND_ZONE}')::date")
  end

  def spend_hour_sql
    Arel.sql("EXTRACT(HOUR FROM (created_at AT TIME ZONE 'UTC' AT TIME ZONE '#{SPEND_ZONE}'))::int")
  end

  def load_db_connections
    conn = ActiveRecord::Base.connection
    pg_version = conn.send(:postgresql_version)
    waiting_select = (
      if pg_version >= 90_600
        "wait_event_type IS NOT NULL AS waiting, wait_event_type, wait_event"
      else
        "waiting, NULL::text AS wait_event_type, NULL::text AS wait_event"
      end
    )
    sql = <<~SQL.squish
      SELECT pid,
             datname,
             usename,
             application_name,
             client_addr,
             backend_start,
             xact_start,
             query_start,
             state_change,
             state,
             #{waiting_select},
             query
      FROM pg_stat_activity
      WHERE datname = current_database()
      ORDER BY COALESCE(query_start, backend_start) DESC
    SQL
    conn.exec_query(sql).to_a
  rescue ActiveRecord::StatementInvalid => e
    Rails.logger.warn("[/system/connections] pg_stat_activity query failed: #{e.message}")
    []
  end

  def load_ws_connections
    server = ActionCable.server
    server.connections.map { |conn|
      env = conn.respond_to?(:env) ? (conn.env || {}) : {}
      user = conn.respond_to?(:current_user) ? conn.current_user : nil
      stats = conn.respond_to?(:statistics) ? conn.statistics : {}
      subs = conn.subscriptions.identifiers.to_a.map { |id|
        parsed = (JSON.parse(id) rescue { "channel" => id })
        {
          channel: parsed["channel"] || id,
          params:  parsed.except("channel"),
        }
      }
      http_headers = env.select { |k, _| k.is_a?(String) && k.start_with?("HTTP_") }
      {
        object_id:            conn.object_id,
        user_id:              user&.id,
        username:             user.respond_to?(:username) ? user&.username : nil,
        identifier:           conn.connection_identifier,
        started_at:           stats[:started_at] || conn.instance_variable_get(:@started_at),
        request_id:           stats[:request_id],
        remote_ip:            env["HTTP_X_FORWARDED_FOR"].to_s.split(",").first&.strip.presence || env["REMOTE_ADDR"],
        user_agent:           env["HTTP_USER_AGENT"],
        referer:              env["HTTP_REFERER"],
        origin:               env["HTTP_ORIGIN"],
        http_headers:         http_headers,
        last_transmitted_at:  conn.respond_to?(:last_transmitted_at) ? conn.last_transmitted_at : nil,
        transmissions_count:  conn.respond_to?(:transmissions_count) ? conn.transmissions_count : nil,
        pings_count:          conn.respond_to?(:pings_count) ? conn.pings_count.to_i : 0,
        last_message_summary: conn.respond_to?(:last_message_summary) ? conn.last_message_summary : nil,
        recent_ids:           conn.respond_to?(:recent_ids) ? (conn.recent_ids || []) : [],
        subscriptions:        subs,
      }
    }
  rescue StandardError => e
    Rails.logger.warn("[/system/connections] ActionCable connections enumeration failed: #{e.message}")
    []
  end
end
