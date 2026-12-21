# The strip's alerts for feature builds and the handoffs they carry: one per
# STEP, whatever mix of builds and handoffs is on it. A build is on exactly
# one step at a time, so nothing is ever shown twice. One on a step names
# itself and links to its PR; several share the step's alert, which counts
# them and links to the Mini's page that lists them all.
#
# A step either waits on the person (a question, a PR to review, a merge to
# pull) or is only news (building, approved, deploying). The waiting ones go
# up as `waiting`, which the strip sorts first; the rest as `info`, or as
# `running` while a session the Mini reports is working on one, so a Mini that
# stops reporting leaves them saying they've gone quiet.
#
# Every change that could move a build calls `refresh!`, which works out every
# step again and touches only the alerts that changed, all in one change to
# the strip.
module BuildAlerts
  module_function

  # Several on a step tap through to the page that lists them.
  INDEX_LABEL = "Claude on the Mini".freeze

  # Arcana's chip for a deploy in progress. A handoff waiting on that deploy
  # says nothing it doesn't, so it steps aside while it's up.
  DEPLOY_KEY = "deploy".freeze

  # What one handoff on the step reads, what one build reads, what several
  # read, and what kind of step it is: `:waiting` on the person, `:failed`,
  # `:finished`, or `:progress` for work going on without them.
  STEPS = {
    asking:    ["Handoff asking you", "Build asking you", "%d builds asking you", :waiting],
    review:    ["Handoff in review", "PR to review", "%d PRs to review", :waiting],
    pull:      ["Handoff to pull", "Merge to pull", "%d merges to pull", :waiting],
    stopped:   ["Handoff stopped", "Build stopped", "%d builds stopped", :waiting],
    stranded:  ["Handoff stranded", "Build stranded", "%d handoffs stranded", :failed],
    unsent:    ["Handoff not sent", "Build not sent", "%d handoffs not sent", :progress],
    sent:      ["Handoff sent", "Build sent", "%d handoffs sent", :progress],
    planning:  ["Handoff planning", "Planning…", "%d planning", :progress],
    auditing:  ["Auditing…", "Auditing…", "%d auditing", :progress],
    building:  ["Handoff building", "Building…", "%d building", :progress],
    testing:   ["Handoff testing", "Testing…", "%d testing", :progress],
    reviewing: ["Handoff reviewing", "Reviewing the PR…", "%d reviewing PRs", :progress],
    held:      ["Handoff held", "PR held", "%d PRs held", :progress],
    approved:  ["Handoff approved", "PR approved", "%d PRs approved", :progress],
    landing:   ["Handoff merging", "Catching up…", "%d merging", :progress],
    shipping:  ["Handoff shipping", "Shipping…", "%d shipping", :progress],
    deploying: ["Handoff deploying", "Deploying…", "%d deploying", :progress],
    shipped:   ["Handoff shipped", "Build shipped", "%d handoffs shipped", :finished],
  }.freeze

  # A builder session's own step (FeatureBuilder.step_of), as the step it
  # shares with everything else on it.
  SESSION_STEPS = {
    planning:  :planning,
    auditing:  :auditing,
    builder:   :building,
    reviewing: :reviewing,
    landing:   :landing,
    shipping:  :shipping,
  }.freeze

  # A shipped handoff is news for this long, unless its alert is cleared first.
  SHIPPED_FOR = 24.hours

  # One thing on a step: the handoff or build, and whether a working session
  # is what put it there.
  Work = Struct.new(:step, :record, :live, keyword_init: true) {
    def handoff?
      record.is_a?(::Handoff)
    end

    def title
      record&.title.presence || "Build"
    end

    def link
      return record.link if handoff?

      record&.pr_url.presence || Rails.application.routes.url_helpers.system_claude_url
    end

    def detail
      return title unless handoff?

      record.stranded_reason || "Kept on #{record.name}"
    end
  }

  def key_for(step)
    "builds:#{step}"
  end

  # Worked out and written in one batch (BackgroundProcess.batch): a build
  # moving from one step to the next takes its old alert down and puts the
  # new one up in the same broadcast, so the strip never shows both, or
  # neither. The batch's lock means a second refresh waits and starts from
  # what this one left.
  def refresh!(user)
    return if user.nil?

    ::BackgroundProcess.batch(user) {
      grouped = works(user).group_by(&:step)
      STEPS.each_key do |step|
        on_step = grouped[step].to_a
        on_step.empty? ? clear(user, step) : show(user, step, on_step)
      end
    }
  rescue StandardError => e
    Rails.logger.warn("[BuildAlerts] refresh failed: #{e.class}: #{e.message}")
    nil
  end

  def works(user)
    listed = FeatureBuilder.sessions.select { |session| session["build_id"] }
    listed = listed.index_by { |session| session["build_id"].to_i }
    deploying_shown = ::BackgroundProcess.live_find(user, DEPLOY_KEY)&.running?
    found = handoff_works(user, listed).reject { |work| work.step == :deploying && deploying_shown }
    found + build_works(user, listed) + unknown_works(user, listed)
  end

  # One for each build the handoffs are with, named for the newest: a second
  # handoff from the same checkout joins the build the first one started, and
  # is the same work. A handoff no build has yet is one of its own.
  def handoff_works(user, listed)
    handoffs = ::Handoff.where(user: user).where(shipped_at: nil)
    handoffs = handoffs.or(::Handoff.where(user: user, shipped_at: shipped_since(user)..))
    handoffs = handoffs.includes(:feature_build).order(:id).to_a
    newest = handoffs.group_by { |handoff| handoff.current_build&.id || [:unsent, handoff.id] }
    newest.values.map(&:last).map { |handoff|
      stage = handoff.stage
      build = handoff.current_build
      session = build && listed[build.id]
      step, live = (
        case stage
        when :building, :review, :approved then build_step(build, session) || :building
        when :deploying then build.lands? ? :deploying : :pull
        else stage
        end
      )
      Work.new(step: step, record: handoff, live: live == true)
    }
  end

  # Builds a handoff doesn't carry: open ones, and merges still to pull.
  def build_works(user, listed)
    builds = ::FeatureBuild.unfinished.where(user: user).where.not(kind: :quick).to_a
    builds |= ::FeatureBuild.to_pull.where(user: user).to_a
    builds.reject { |build| FeatureBuilder.handed_off?(build) }.filter_map { |build|
      step, live = build_step(build, listed[build.id])
      Work.new(step: step, record: build, live: live == true) if step
    }
  end

  # A builder the Mini says is working on a build this side has no record of.
  def unknown_works(user, listed)
    return [] unless user == ::User.me

    known = ::FeatureBuild.where(id: listed.keys).pluck(:id)
    listed.except(*known).values.select { |session| session["working"] }.map {
      Work.new(step: :building, record: nil, live: true)
    }
  end

  # The step a build is on, and whether a working session put it there (or
  # is about to, for one still starting). Nil for one that isn't on any:
  # running with no session listed, or merged and past waiting on anyone.
  def build_step(build, session)
    return :pull if build.merge_sha.present? && !build.lands? && build.pulled_at.nil?
    return [:testing, true] if session&.dig("working") && session["testing"]
    return [SESSION_STEPS.fetch(FeatureBuilder.step_of(build)), true] if session&.dig("working")
    return if build.merge_sha.present?

    queue = MergeQueue.state(build) if build.pr_url.present?
    return :asking if queue == :answer || (queue.nil? && (session || build.question.present?))
    return :review if queue == :review
    return queue if queue

    [SESSION_STEPS.fetch(FeatureBuilder.step_of(build)), true] if build.status_starting?
  end

  # Shipped handoffs stay news for a day, or until their alert is cleared.
  def shipped_since(user)
    cleared = ::BackgroundProcess.where(user: user, key: key_for(:shipped)).maximum(:finished_at)
    [SHIPPED_FOR.ago, cleared].compact.max
  end

  def show(user, step, on_step)
    one_handoff, one_build, several, kind = STEPS.fetch(step)
    one = on_step.one? ? on_step.first : nil
    name = (one&.handoff? ? one_handoff : one_build) if one
    name ||= format(several, on_step.length)
    state = state_for(kind, on_step)
    links = [
      (one ? { label: one.title, url: one.link } : { label: INDEX_LABEL, url: index_url }),
    ]
    detail = one ? one.detail : on_step.map(&:title).uniq.join(", ")
    live = ::BackgroundProcess.live_find(user, key_for(step))
    return if state != :running && unchanged?(live, name, state, detail, links)

    ::BackgroundProcess.note(
      user:   user,
      key:    key_for(step),
      name:   name,
      state:  state,
      detail: detail,
      links:  links,
      source: :mac,
    )
  end

  def state_for(kind, on_step)
    return kind unless kind == :progress

    on_step.any?(&:live) ? :running : :info
  end

  def unchanged?(live, name, state, detail, links)
    return false if live.nil?

    probe = ::BackgroundProcess.new(name: name, detail: detail, links: links)
    live.state == state.to_s && live.name == probe.name && live.detail == probe.detail &&
      live.links == probe.links
  end

  def clear(user, step)
    return if ::BackgroundProcess.live_find(user, key_for(step)).nil?

    ::BackgroundProcess.clear(user: user, key: key_for(step))
  end

  def index_url
    Rails.application.routes.url_helpers.system_claude_url
  end
end
