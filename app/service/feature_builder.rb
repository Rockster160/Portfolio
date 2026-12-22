# The Rails half of `/feature`. Typed in a Familiar thread, it starts a Feature
# Builder on the Mini (~/code/Byte/builder.rb): a Claude session in its own
# worktree and branch, reached from the Claude app, that asks, builds and opens
# a ByteSlime PR. The request stays in the thread as the person's own message,
# and the thread gets one system message, rewritten as the build starts and
# given the session's link, then one when its PR is open, and one each time it
# stops to ask its owner something, carrying the question in full. Its plan is recorded but not announced: the session builds straight on
# from it without waiting for a go. Nothing else is said there.
#
# A build can also be started from a row on /system/feature_requests, and then
# speaks in the owner's primary Familiar thread and moves the request along with
# it: planned when it starts, shipped when its PR is merged.
#
# A question is answered from Familiar either by replying to any message about the
# build (the request itself included) or by telling the familiar (`answer_build`);
# both type the answer into the session. A reply with no question open goes in
# the same way, as more to go on. When master moves, the Mini has each open PR
# that no longer merges catch up with it, one build at a time (`sync`).
#
# This side also carries GitHub's comments back to the session, and keeps the
# chip and the system page that say which Claude sessions are working on
# Portfolio on the Mini. A comment that reaches a session shows how it stands
# as ByteSlime's reaction on it, set by the Mini as it happens: 👀 typed in,
# 👍 read and being worked on, then 🚀 pushed, 😄 answered with nothing to
# push, or 👎. Rails only says 👎, for one the build ended before it reached.
# One nothing will act on (a build that's over, a PR that isn't a build's, an
# approval with nothing to say) gets no reaction at all.
module FeatureBuilder
  module_function

  # Only the owner's words on a PR are instructions. ByteSlime's own replies
  # come back through the same webhook and must not start another turn.
  REVIEWER = "Rockster160".freeze

  # GitHub's webhook secret, set once by a script and pasted into the repo's
  # webhook settings.
  SECRET_KEY = :feature_builder_github_secret

  # Feedback is held this long before it goes to the session, so a review with
  # several line comments arrives as one message instead of a burst of turns.
  GATHER_FOR = 30.seconds

  # The Mini reports every two minutes while anything is listed. Three missed
  # reports and the list is taken to be stale rather than still true.
  REPORT_STALE_AFTER = 6.minutes

  CHIP_KEY = :"mini:claude"

  # What the chip's link says it opens: the kind of work, since every one of
  # them opens the Mini's page.
  LINK_LABELS = {
    audit:  "Daily Audit",
    quick:  "Quick question",
    claude: "Claude",
  }.freeze

  # The looks a builder's owner's own pet holds while their builds are in each
  # state: at the laptop while one works, thinking while one is asking them
  # something, pleased with the job while a PR waits on their review. All low,
  # so a mood in a reply or an omen shows over them and the pet comes back to
  # them when idle. Asking outranks working, and a PR gives way to both.
  LOOKS = {
    building: { key: :"mini:building", face: :working,      strength: 20 },
    asking:   { key: :"mini:asking",   face: :thinking,     strength: 25 },
    reviewed: { key: :"mini:pr_ready", face: :accomplished, strength: 15 },
  }.freeze
  LOOK_KEYS = LOOKS.values.pluck(:key).freeze

  # The request, posted as the person's own message.
  REQUEST_KIND = :feature_request

  USAGE = "usage: `/feature add WHAT TO BUILD`".freeze

  # How every build talks, handed to it with its request. Each message a turn
  # ends with reaches its owner's phone as a push.
  TEXTING = <<~TXT.chomp.freeze
    HOW TO TALK
    Every message you end a turn with reaches the owner's phone as a text. Write it like one: a few short lines to take in at a glance, the answer first, no headings, no debrief. Questions are numbered so each can be answered by number. Detail belongs in the ticket, the PR or the script, not in the messages.
  TXT

  # A build's last message before it stopped, kept as the question it's asking.
  # One can run long; past this it's cut and the session has the rest.
  QUESTION_LIMIT = 4000

  # ---- starting one ----

  # `/feature add ...` (or just `/feature ...`). Returns the command as the
  # person's own message, which the slash command hands back as the echo of
  # what they typed: `typed`, word for word, defaulting to the command it
  # stands for. `local_id` is the client's optimistic bubble, which that
  # message takes over. `attachment_signed_ids` are images sent along with the
  # command, already uploaded to /familiar/uploads: the build is given them, and
  # the request shows them.
  def start!(user:, conversation:, text:, typed: nil, local_id: nil, attachment_signed_ids: [])
    request = text.to_s.strip.sub(/\Aadd\b\s*/i, "")
    return say(conversation, USAGE) if request.empty?

    said = typed.presence || "/feature add #{request}"
    posted = nil
    launch!(
      user:                  user,
      conversation:          conversation,
      request:               request,
      attachment_signed_ids: attachment_signed_ids,
    ) { |build|
      posted = post_request!(build, conversation, said, { local_id: local_id }.compact)
    }
    posted
  end

  # The Build button on a feature request. Returns the build, or nil when the
  # request isn't one that can be built (FeatureRequest#buildable?).
  def start_from_request!(feature_request, user:, notes: nil, attachment_signed_ids: [])
    return nil unless feature_request.buildable?

    request = [
      feature_request.title,
      feature_request.body,
      notes.to_s.strip.presence&.then { |text| "Notes: #{text}" },
    ].compact.join("\n\n")

    feature_request.update!(status: :planned)
    launch!(
      user:                  user,
      conversation:          Conversation.for_self_initiated(user),
      request:               request,
      title:                 feature_request.title,
      feature_request:       feature_request,
      attachment_signed_ids: attachment_signed_ids,
    )
  end

  # `title` is a name already chosen, kept as it is. Without one the build is
  # named for `title_from` (the request, unless given something shorter that
  # says what it's about) by a model as it starts (FeatureBuilder::Title), and
  # goes by the request's first line only until then.
  # A block is given the build before its status line is posted, so what's
  # posted there reads above it.
  #
  # A build with a `parent` posts no card of its own: it takes over its
  # parent's, which from then on shows this build and answers to it.
  def launch!(
    user:,
    conversation:,
    request:,
    feature_request: nil,
    title: nil,
    title_from: nil,
    kind: :feature,
    parent: nil,
    attachment_signed_ids: [])
    build = FeatureBuild.create!(
      user:            user,
      conversation:    conversation,
      feature_request: feature_request,
      parent:          parent,
      title:           FeatureBuild.title_for(title.presence || request),
      request:         without_session_links(request),
      kind:            kind,
    )
    blobs = blobs_for(attachment_signed_ids)
    build.images.attach(blobs) if blobs.any?
    if conversation
      yield build if block_given?
      take_over_card!(build) || post_card!(build, conversation)
    end
    refresh_looks!(user)
    FeatureBuildStartWorker.perform_async(build.id, title.present? ? nil : (title_from.presence || request))
    build
  end

  # A Claude session's Remote Control link.
  SESSION_LINK = %r{https://claude\.ai/code/session_\w+}

  # The request is the session's first prompt, so it is on the new pane's
  # screen as it starts, and the Mini takes the first session link it finds
  # there as the new session's own. A brief quoting an earlier build's
  # messages carries that build's link, which would be found first.
  def without_session_links(request)
    request.to_s.gsub(SESSION_LINK, "(session link)")
  end

  def post_card!(build, conversation)
    message = say(conversation, build.status_line, feature_build_id: build.id)
    build.update!(message: message)
  end

  # The parent's card, now this build's: rewritten to show it, and a reply to
  # it reaches this session. Nil when the parent has no card to take.
  def take_over_card!(build)
    message = build.parent&.message
    return nil if message.nil? || message.conversation_id != build.conversation_id

    message.update!(metadata: message.metadata.to_h.merge("feature_build_id" => build.id))
    build.update!(message: message)
    repaint!(build)
    true
  end

  # `waiting_at` isn't kept: it's the Mini saying a turn just ended with
  # nothing announced in it, so the session is waiting on an answer.
  # `question` comes with it: the last thing that turn said. `choices` come
  # with a prompt of Claude Code's own, and are buttons on its card, not kept.
  MINI_FIELDS = %w[
    status
    branch
    session_id
    rc_url
    pr_number
    pr_url
    error
    planned_at
    waiting_at
    question
    choices
    closed_reason
    rereview
  ].freeze

  def post_request!(build, conversation, body, metadata)
    message = conversation.messages.create!(
      user:         build.user,
      direction:    :outbound,
      state:        :sent,
      body:         body,
      metadata:     { kind: REQUEST_KIND, source: :feature_builder, feature_build_id: build.id }.merge(metadata),
      delivered_at: Time.current,
    )
    message.files.attach(build.images.blobs) if build.images.attached?
    broadcast(message)
    message
  end

  # The Mini telling us how a build is going (PATCH /webhooks/familiar/builds/:id).
  # The thread hears about three things only: the session's link, folded into
  # the message it already has, the PR, once, and each turn that ends waiting
  # on the owner without it. A plan only moves the chip from planning to
  # building.
  def update_from_mini!(build, attributes)
    attributes = attributes.to_h.stringify_keys.slice(*MINI_FIELDS).compact_blank
    return closed!(build, attributes) if attributes["closed_reason"].present?
    return rereview!(build, attributes["rereview"]) if attributes["rereview"].present?

    waiting = attributes.delete("waiting_at").present?
    question = attributes.delete("question")
    choices = Array(attributes.delete("choices"))
    if question
      attributes.merge!("question" => question.first(QUESTION_LIMIT), "asked_at" => Time.current)
    elsif waiting && build.kind_quick?
      # A quick turn's answer is only ever this turn's, never one already said.
      attributes.merge!("question" => nil, "asked_at" => nil)
    end
    # A ticket posted again after a change keeps the time it was first posted.
    attributes.delete("planned_at") if build.planned_at.present?
    planned = attributes["planned_at"].present?
    announce_pr = attributes["pr_url"].present? && build.pr_url.blank?
    build.update!(attributes)
    repaint!(build)
    announce_pr!(build) if announce_pr
    announce_waiting!(build, choices: choices) if waiting && !announce_pr
    MergeQueue.enqueue!(build) if announce_pr
    # Handed the merge, it stopped without merging, closing or asking for a
    # review: whatever it said is for the owner, and it needs approving again.
    MergeQueue.released!(build) if waiting && build.reload.landing_at
    refresh_chip!(build.user) if planned
    refresh_needs_you!(build.user)
    MergeQueue.advance!(build.user)
    build
  end

  # Handed the merge, the session changed something the owner should see
  # again (`builder-pr rereview`): it has commented and asked for a review on
  # the PR, and gives up its approval and its turn.
  def rereview!(build, comment)
    announce!(
      build,
      build.card(
        "Needs another review: #{comment}",
        links: [build.pr_markdown, build.link_markdown],
      ),
      "Review again: #{build.full_title}",
    )
    MergeQueue.released!(build)
    refresh_needs_you!(build.user)
    build
  end

  # The session closed itself (`builder-pr close`): what it was asked for is
  # already in master, or needed no code. The Mini closes the PR and removes the
  # worktree on its own; this records why, and says so in the thread. The why
  # is said once, in the message: the card only says it closed itself.
  def closed!(build, attributes)
    build.update!(
      **attributes.slice("closed_reason", "pr_number", "pr_url"),
      status:        :finished,
      finished_at:   Time.current,
      question:      nil,
      asked_at:      nil,
      closed_itself: true,
    )
    # A build only closes itself when nothing is left for a builder to do: what
    # was asked is already live, or needs no code. Left planned, the request
    # would offer Build again, and the next build would close the same way.
    request = build.feature_request
    request.update!(status: :shipped) if request && (request.status_open? || request.status_planned?)
    repaint!(build)
    announce!(
      build,
      build.card(
        "Closed itself#{build.scripts_note}: #{build.closed_reason}",
        links:   [],
        scripts: build.script_links,
      ),
      "Closed: #{build.full_title}",
    )
    refresh_chip!(build.user)
    refresh_needs_you!(build.user)
    MergeQueue.released!(build)
    build
  end

  CANCELED_REASON = "canceled from the Claude page".freeze

  # The Cancel button: the Mini closes the session and the PR and removes the
  # worktree and the branch on its own once it has said yes. False when it
  # didn't answer, and the build is left as it was.
  # rubocop:disable Naming/PredicateMethod -- this sends; the boolean is whether it got there
  def cancel!(build, reason: CANCELED_REASON)
    return true if build.status_finished?

    told = MacAgent.builder(
      :cancel,
      build_id:  build.id,
      repo:      build.repo,
      pr_number: build.pr_number,
      branch:    build.branch,
    )
    return false unless told

    build.update!(
      status:        :finished,
      finished_at:   Time.current,
      closed_reason: reason,
      question:      nil,
      asked_at:      nil,
    )
    repaint!(build)
    refresh_chip!(build.user)
    refresh_needs_you!(build.user)
    MergeQueue.released!(build)
    true
  end
  # rubocop:enable Naming/PredicateMethod

  # Rewrites the build's one message in place, the way an omen's bubble is.
  def repaint!(build)
    message = build.message
    return if message.nil? || message.body == build.status_line

    message.update!(body: build.status_line)
    broadcast(message, update: true)
  end

  # Each message about a build that links a script says, after the link, what
  # the script is doing: rewritten whenever that changes.
  def repaint_script_links!(script)
    url = ProductionScripts::Card.url(script)
    link = /\]\(#{Regexp.escape(url)}\) \([^)\n]*\)/
    scope = Message.where(user_id: script.user_id).where("messages.metadata->>'source' = 'feature_builder'")
    scope = scope.where("messages.metadata->>'kind' = 'system'")
    scope = scope.where("messages.body LIKE ?", "%(#{ActiveRecord::Base.sanitize_sql_like(url)}) (%")
    scope.find_each { |message|
      body = message.body.gsub(link, "](#{url}) (#{script.status_label})")
      next if body == message.body

      message.update!(body: body)
      broadcast(message, update: true)
    }
  end

  def announce_pr!(build)
    move_card!(build, "PR ready: #{build.full_title}")
  end

  # The build's card, posted again at the bottom of the thread and taken away
  # from where it was, so the news pushes and the thread still holds one card
  # for the build, the one that keeps up, rather than a live one further up
  # and a copy below that never changes again. Every build speaking on the old
  # card (a parent and the session carrying it on) moves with it.
  def move_card!(build, push_title)
    old = build.message
    message = announce!(build, build.status_line, push_title)
    return if message.nil?

    build.update!(message: message)
    return if old.nil? || old == message

    FeatureBuild.where(message_id: old.id).update_all(message_id: message.id)
    remove!(old)
  end

  def remove!(message)
    message.destroy!
    MonitorChannel.broadcast_to(message.user, {
      id:      :familiar,
      channel: :familiar,
      data:    {
        kind:            :message_deleted,
        message_id:      message.id,
        conversation_id: message.conversation_id,
      },
    })
  end

  def announce_waiting!(build, choices: [])
    return if build.status_finished? || build.status_failed?
    return announce_answer!(build) if build.kind_quick?

    push_title = "Waiting on you: #{build.full_title}"
    if build.question.blank?
      return announce!(build, waiting_card(build, "Waiting on you"), push_title)
    end

    step = "Asking, reply to this to answer:\n#{build.question}"
    buttons = QuestionCard.buttons(choices).any?
    message = announce!(
      build,
      waiting_card(build, step),
      push_title,
      metadata: { QuestionCard::MARK => true },
      push:     !buttons,
    )
    QuestionCard.attach!(message, build, choices, push_title: push_title) if message && buttons
    message
  end

  # A `/q` turn's last message is its answer, so that is the step, word for
  # word. A turn that ended with no text still says so, so the thread is never
  # left waiting on an answer that isn't coming.
  def announce_answer!(build)
    step = build.question.presence || "Finished a turn, but no answer came back from it"
    announce!(build, waiting_card(build, step), build.full_title)
  end

  # A build that stops to ask still has its PR, and the answer often needs it
  # open, so the card links it beside the session the same as a running card.
  def waiting_card(build, step)
    build.card(step, links: [build.pr_markdown, build.link_markdown], scripts: build.script_links)
  end

  # A production script a session sent, as a card in its thread to read and
  # approve there (ProductionScripts::Card).
  def script_sent!(script, updated: false)
    ProductionScripts::Card.post!(script, updated: updated)
  end

  # The script a session carrying on from another is sending in place of one
  # of its parent's: the same title, and not yet run. It replaces that one
  # rather than standing beside it, since it was started to change it.
  def replaced_script(build, title)
    return nil if build&.parent.nil? || title.blank?

    scope = build.parent.production_scripts.where(title: title)
    scope.where(status: [:pending, :approved, :failed]).order(:created_at).last
  end

  def announce!(build, text, push_title, metadata: {}, push: true)
    target = build.conversation
    target = Conversation.for_self_initiated(build.user) if target.nil? || target.archived?
    return if target.nil?

    ::Familiar::CompanionDelivery.deliver_plain(
      user:         build.user,
      conversation: target,
      text:         text,
      metadata:     {
        "kind"             => "system",
        "source"           => "feature_builder",
        "feature_build_id" => build.id,
      }.merge(metadata.stringify_keys),
      push_title:   push_title,
      push:         push,
    )
  end

  # Loose blobs from /familiar/uploads. A tampered or expired id is dropped, the
  # same as on a message.
  def blobs_for(signed_ids)
    Array(signed_ids).compact_blank.filter_map { |signed_id| ActiveStorage::Blob.find_signed(signed_id) }
  end

  # Images as {filename, content_type, url}, the shape the Mini downloads from.
  # Only formats Claude reads, and a URL that can't be built is left out rather
  # than taking the rest down with it.
  def image_sources(files)
    files.filter_map { |file|
      next unless ImageNormalizer::PASSTHROUGH_TYPES.include?(file.content_type.to_s)

      url = image_url(file)
      url && { filename: file.filename.to_s, content_type: file.content_type.to_s, url: url }
    }
  end

  def image_url(file)
    file.url(expires_in: Message::SOURCE_URL_TTL)
  rescue StandardError => e
    Rails.logger.warn("[FeatureBuilder] image url failed for blob #{file.blob_id}: #{e.class}: #{e.message}")
    nil
  end

  # ---- answering from Familiar ----

  # The build a reply in the thread is aimed at: any message posted about it,
  # the request and the replies to it included, finished or not.
  def replied_to(user, message)
    id = message.metadata.to_h["feature_build_id"]
    id.present? ? FeatureBuild.find_by(user: user, id: id) : nil
  end

  # Whether a person's message went to a build instead of to the familiar.
  def sent_to_build?(message)
    message.outbound? && message.metadata.to_h["feature_build_id"].present?
  end

  # Builds with a question out to their owner, oldest first. What the familiar matches
  # an answer typed without a reply against. A `/q`'s last message is an
  # answer, not a question, and is replied to directly.
  def asking(user)
    scope = FeatureBuild.unfinished.where(user: user).where.not(kind: :quick)
    scope.where.not(question: nil).order(:asked_at)
  end

  # Every session whose last turn is waiting on its owner, `/q`s included: what
  # the familiar weighs a message typed without a reply against. A `/q` often ends a
  # turn on a question of its own ("should I start a /feature for it?"), and
  # the answer to it is typed as a plain message as often as a reply.
  def awaiting_reply(user)
    scope = FeatureBuild.unfinished.where(user: user)
    scope.where.not(question: nil).order(:asked_at)
  end

  # Types `text` into the build's session as its owner's next message, with
  # `images` ({filename, content_type, url}) downloaded on the Mini and listed
  # under it. `choice` is the number of one of a Claude Code prompt's choices
  # instead, which the Mini presses rather than typing anything. False when
  # the Mini didn't take it, and the question stays open.
  # rubocop:disable Naming/PredicateMethod -- these send; the boolean is whether it got there
  def answer!(build, text, images: [], choice: nil)
    fields = { build_id: build.id, text: text.to_s }
    fields[:attachments] = images if images.any?
    fields[:choice] = choice.to_i if choice
    return false unless MacAgent.builder(:message, **fields)

    build.update!(question: nil, asked_at: nil)
    refresh_needs_you!(build.user)
    true
  end

  # The message being answered when its images go along with an answer told to
  # the familiar: the last thing the person said, and only when it carries images.
  def latest_images_message(conversation)
    return nil if conversation.nil?

    latest = conversation.messages.spoken.recent.first
    latest if latest&.model_image_sources.present?
  end

  # A reply typed at one of the build's messages: an answer when it's asking,
  # more to go on when it isn't. Said in the thread when it didn't get there,
  # since nothing else would show it. `target` is the message replied to: on a
  # production script's card, the session is told which script it's about.
  def answer_from_thread!(build, message, target: nil)
    script = ProductionScripts::Card.script_for(target)
    if build.status_finished? || build.status_failed?
      # A `/q` that has closed carries on in a new session of its own, and so
      # does any build whose script is being asked to change: that is work a
      # quick session can do on its own.
      if build.kind_quick? || script
        return FeatureBuilder::Quick.resume!(build, message, script: script).present?
      end

      over = build.status_failed? ? "Never started" : "Finished"
      say(
        message.conversation,
        build.card("#{over}, so there's no session left to send that to", links: []),
        feature_build_id: build.id,
      )
      return false
    end
    text = script ? script_reply(script, message.body) : message.body
    return true if answer!(build, text, images: message.model_image_sources)

    say(
      message.conversation,
      build.card("Couldn't reach the Mini, so that reply didn't get to it"),
      feature_build_id: build.id,
    )
    false
  end
  # rubocop:enable Naming/PredicateMethod

  # A reply to a script's card, as the session that wrote it is given it.
  def script_reply(script, text)
    <<~TXT.strip
      About production script ##{script.id}, "#{script.title}" (#{ProductionScripts::Card.url(script)}):

      #{text.to_s.strip}

      To change it, send it again with `builder-pr script` under the same title. It replaces this one, and needs approving again.
    TXT
  end

  # ---- GitHub ----

  def valid_signature?(body, signature)
    secret = DataStorage[SECRET_KEY].to_s
    return false if secret.blank? || signature.blank?

    expected = "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", secret, body)}"
    ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
  end

  # Returns what it did, for the webhook's response and the log. Every repo a
  # build can be for sends here (Repos), and says which it is.
  def github!(event, payload)
    repo = payload.dig("repository", "full_name").presence || Repos::PORTFOLIO
    recorded = record_pr!(payload, repo)
    said = (
      case event.to_s
      when "pull_request"                then pull_request!(payload, repo)
      when "pull_request_review"         then review!(payload, repo)
      when "pull_request_review_comment" then line_comment!(payload, repo)
      when "issue_comment"               then pr_comment!(payload, repo)
      when "push"                        then push!(payload, repo)
      else :ignored
      end
    )
    # Only once the event itself is in: changes asked for in the review that
    # brought the PR in take its approval away before the line can move.
    MergeQueue.advance!(recorded.user) if recorded
    said
  end

  # The Mini says a build's PR is open, and GitHub says so again with every
  # event on it except a conversation comment, which carries no branch.
  # Either is enough, so a report lost to a restart is made up by the next
  # thing that happens on the PR. Returns the build when it was missing it.
  def record_pr!(payload, repo)
    pull_request = payload["pull_request"].to_h
    return if pull_request["html_url"].blank? || payload["action"] == "closed"

    build = FeatureBuild.for_pull_request(pull_request, repo: repo)
    return if build.nil? || build.pr_url.present? || build.status_finished?

    build.update!(pr_number: pull_request["number"], pr_url: pull_request["html_url"])
    repaint!(build)
    announce_pr!(build)
    MergeQueue.enqueue!(build)
    refresh_needs_you!(build.user)
    build
  end

  # Master moved: the Mini checks every open PR against it and brings the
  # ones that no longer merge back in line (FeatureBuildSyncWorker). Only
  # Portfolio's: a PR in another repo is its owner's to merge.
  def push!(payload, repo=Repos::PORTFOLIO)
    return :ignored unless Repos.portfolio?(repo)

    branch = payload["ref"].to_s.delete_prefix("refs/heads/")
    return handoff_pushed!(branch) unless branch == "master"
    return :ignored unless FeatureBuild.portfolio.unfinished.where.not(pr_url: nil).exists?

    FeatureBuildSyncWorker.perform_async
    :syncing
  end

  # A builder pushed work that was handed off from the laptop: the laptop syncs,
  # which brings the worktree its session went on in up to the branch. Only
  # reaches it at home; away, the session catches up on its next prompt.
  def handoff_pushed!(branch)
    handed_off = Handoff.where(shipped_at: nil).any? { |handoff|
      handoff.current_build&.branch == branch
    }
    return :ignored unless handed_off

    MacSyncWorker.perform_async(true)
    :syncing_laptop
  end

  # A PR body heading for steps a person still has to take once it's merged: an
  # app to create, a setup command to run.
  SETUP_AFTER_MERGE_RX = /^\#{1,6}\s*After merg/i
  # The label the builder puts on a PR whose change only takes effect after a
  # full restart (`builder-pr merge --restart`).
  RESTART_LABEL = :restart

  def pull_request!(payload, repo=Repos::PORTFOLIO)
    return :ignored unless payload["action"] == "closed"

    build = FeatureBuild.for_pull_request(payload["pull_request"], repo: repo)
    return :unknown if build.nil?
    return :ignored if build.status_finished?

    merged = payload.dig("pull_request", "merged") == true
    # Saved before anything else so the merge queue holds for its deploy, even
    # while the Mini is still to be told. In another repo, it's what the
    # laptop's checkout has to have for the build to be pulled.
    if merged
      build.update!(
        merge_sha:         payload.dig("pull_request", "merge_commit_sha"),
        setup_after_merge: SETUP_AFTER_MERGE_RX.match?(payload.dig("pull_request", "body").to_s),
      )
      deploy!(build, payload["pull_request"])
    end
    unless MacAgent.builder(:finish, build_id: build.id, merged: merged)
      FeatureBuildFinishWorker.perform_in(FeatureBuildFinishWorker::RETRY_IN, build.id, merged)
      return :mini_unreachable
    end

    finished!(build, merged: merged)
    :finished
  end

  # A merge in a repo with a deploy of its own puts it live, with a full
  # restart when the PR carries RESTART_LABEL.
  def deploy!(build, pull_request)
    return if Repos.deploy_for(build.repo).nil?

    labels = Array(pull_request.to_h["labels"]).filter_map { |label| label.to_h["name"]&.to_sym }
    FeatureBuildDeployWorker.perform_async(build.id, labels.include?(RESTART_LABEL))
  end

  def deploy_failed!(build, reason)
    build.update!(error: reason)
    announce!(
      build,
      build.card("Merged, but it didn't go live: #{reason}", links: [build.pr_markdown]),
      "Didn't go live: #{build.full_title}",
    )
  end

  # The Mini has closed the session and removed the worktree and the branch.
  def finished!(build, merged:)
    build.update!(status: :finished, finished_at: Time.current)
    build.feature_request&.update!(status: :shipped) if merged
    refresh_needs_you!(build.user)
    MergeQueue.released!(build)
  end

  def review!(payload, repo=Repos::PORTFOLIO)
    review = payload["review"].to_h
    return :ignored unless payload["action"] == "submitted" && owner?(review["user"])

    # An approval puts it in line to merge, and changes asked for take it out.
    # Line comments arrive as their own events. The review itself only adds
    # something when it has words of its own or asks for changes.
    build = FeatureBuild.for_pull_request(payload["pull_request"], repo: repo)
    approved = review["state"] == "approved"
    MergeQueue.approve!(build) if approved && build && !build.status_finished?
    MergeQueue.unapprove!(build) if review["state"] == "changes_requested" && build
    body = review["body"].to_s.strip
    return (approved ? :approved : :ignored) if body.empty? && review["state"] != "changes_requested"

    heading = review["state"] == "changes_requested" ? "Changes requested" : "Review"
    text = "#{heading}#{reference(:review, review)}: #{body.presence || "see the comments"}"
    feedback!(build, text, subject: subject_of(review))
  end

  def line_comment!(payload, repo=Repos::PORTFOLIO)
    comment = payload["comment"].to_h
    return :ignored unless payload["action"] == "created" && owner?(comment["user"])

    where = [comment["path"], comment["line"] || comment["original_line"]].compact.join(":")
    text  = "On `#{where}`#{reference(:comment, comment)}: #{comment["body"].to_s.strip}"
    build = FeatureBuild.for_pull_request(payload["pull_request"], repo: repo)
    feedback!(build, text, subject: subject_of(comment))
  end

  def pr_comment!(payload, repo=Repos::PORTFOLIO)
    comment = payload["comment"].to_h
    return :ignored unless payload["action"] == "created" && owner?(comment["user"])
    # An issue comment is on a PR when the issue carries a `pull_request` key.
    return :ignored unless payload["issue"].to_h.key?("pull_request")

    build = FeatureBuild.for_pr_number(payload.dig("issue", "number"), repo: repo)
    text = "Comment#{reference(:comment, comment)}: #{comment["body"].to_s.strip}"
    feedback!(build, text, subject: subject_of(comment))
  end

  # The id a session names a comment by when it couldn't finish it
  # (`builder-pr failed`).
  def reference(kind, item)
    item["id"].present? ? " (#{kind} #{item["id"]})" : ""
  end

  # What a reaction is set on: the node id, which GitHub's GraphQL API takes
  # for a comment and a review alike, and the id the session knows it by.
  def subject_of(item)
    return nil if item["node_id"].blank?

    { id: item["id"], node_id: item["node_id"] }
  end

  # The one reaction Rails asks for: 👎 on comments that never reached the build's session. The
  # rest say what the session did with them, so the Mini sets them as it happens
  # (~/code/Byte/builder.rb), and a Mini that's down leaves a comment with none.
  def never_reached!(build, subjects)
    subjects = subjects.compact
    return if subjects.empty?

    FeatureBuildReactionWorker.perform_async(build&.id, subjects.map(&:stringify_keys), "thumbs_down")
  end

  def owner?(user)
    user.to_h["login"].to_s.casecmp?(REVIEWER)
  end

  # Held on the build until it's gone quiet (FeatureBuilderFeedbackWorker).
  # `subject` is the comment's, which goes to the Mini with it.
  def feedback!(build, text, subject: nil)
    return :unknown if build.nil?
    return :ignored if build.status_finished?

    item = { "text" => text, "at" => Time.current.iso8601, "subject" => subject&.stringify_keys }
    build.with_lock { build.update!(feedback: build.feedback + [item.compact]) }
    FeatureBuilderFeedbackWorker.perform_in(GATHER_FOR, build.id)
    :queued
  end

  # Everything said on the PR since the last hand-off, as one prompt. Nil when
  # there's nothing, or when something newer is still inside its quiet window:
  # the job queued for that one sends the lot. The caller clears `feedback`
  # once the Mini has it.
  def gather(build)
    waiting = build.feedback
    return nil if waiting.empty?
    return nil if Time.zone.parse(waiting.last["at"].to_s) > (GATHER_FOR - 2.seconds).ago

    lines = waiting.map { |item| "- #{item["text"]}" }
    "PR feedback from #{REVIEWER}:\n\n#{lines.join("\n")}"
  end

  def say(conversation, text, metadata={})
    message = conversation.messages.create!(
      user:         conversation.user,
      direction:    :inbound,
      state:        :delivered,
      body:         text,
      metadata:     { kind: :system, source: :feature_builder }.merge(metadata),
      delivered_at: Time.current,
    )
    broadcast(message)
    message
  end

  def broadcast(message, update: false)
    MonitorChannel.broadcast_to(message.user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :message, message: message.as_wire, update: update }.compact_blank,
    })
  end

  # ---- the Mini's Claude sessions ----

  def storage_key(machine)
    :"claude_sessions_#{machine}"
  end

  SESSION_FIELDS = %w[conversation_id build_id kind working testing started_at].freeze

  def report_sessions!(machine:, sessions:)
    listed = Array(sessions).map { |session| session.to_h.stringify_keys.slice(*SESSION_FIELDS) }
    DataStorage[storage_key(machine)] = { reported_at: Time.current.iso8601(6), sessions: listed }
    if machine.to_s == "mini"
      answered_elsewhere!(listed)
      repaint_open_cards!
      refresh_chip!(User.me)
      refresh_needs_you!(User.me)
      refresh_look!
    end
    listed
  end

  # What the Mini last said is running, or nothing once that report is stale.
  def sessions(machine: :mini)
    return [] if sessions_reported_at(machine: machine).nil?

    stored = DataStorage[storage_key(machine)].to_h.with_indifferent_access
    Array(stored[:sessions]).map { |session| session.to_h.stringify_keys }
  end

  # A card says whether its session is working or at rest, which only the
  # Mini's report knows.
  def repaint_open_cards!
    FeatureBuild.where(status: :running).find_each(&:repaint_card)
  end

  # A build working again was answered some other way (the Claude app, the
  # pane), so its question is no longer open.
  def answered_elsewhere!(listed)
    working = listed.select { |session| session["working"] && session["build_id"] }
    return if working.empty?

    ids = working.map { |session| session["build_id"].to_i }
    FeatureBuild.where(id: ids).where.not(question: nil).find_each { |build|
      build.update!(question: nil, asked_at: nil)
    }
  end

  # A builder's step, read off its build: planning (or auditing, for an audit)
  # until its ticket is posted, then building, then reviewing once its PR is
  # open, catching up while it lands, and shipping once it has merged. Whatever
  # the step, a build the Mini sees running its tests is testing for as long as
  # they run.
  def kind_of(session, conversations, builds={})
    if session["kind"].to_s == "builder"
      build = builds[session["build_id"].to_i]
      return :quick if build&.kind_quick?
      return :testing if session["testing"]
      return :builder if build.nil?

      return step_of(build)
    end
    return :questions if session["kind"].to_s == "questions"

    conversations[session["conversation_id"].to_i]&.name == DailyAudit::NAME ? :audit : :claude
  end

  def step_of(build)
    return :shipping if build.merge_sha.present?
    return :landing if MergeQueue.landing?(build)
    return :reviewing if build.pr_url.present?
    return :builder if build.planned_at.present?

    build.kind_audit? ? :auditing : :planning
  end

  # The sessions that stay open when they have nothing to do: idle, they're
  # at rest rather than waiting on anyone.
  AT_REST_KINDS = %i[questions quick claude audit].freeze

  def at_rest?(kind)
    AT_REST_KINDS.include?(kind)
  end

  # Two to four words on the chip, saying what is working right now. Builds
  # are on the build alerts (BuildAlerts), one per step, and the standing
  # questions session never is anywhere: it's always open, so it would read as
  # work going on when nothing is.
  def chip_name(kinds)
    return nil if kinds.empty?
    return "#{kinds.length}x Claude running" unless kinds.one?

    {
      audit:  "Auditing…",
      quick:  "Looking into it…",
      claude: "Claude working…",
    }.fetch(kinds.first)
  end

  def link_label(kinds)
    kinds.one? ? LINK_LABELS.fetch(kinds.first) : "Claude on the Mini"
  end

  # A build carrying a handoff already has that handoff's chip on the hero for
  # its whole life, so it stays off this one. The handoff may sit on the build
  # this one carries on from.
  def handed_off?(build)
    while build
      return true if build.handoffs.exists?(shipped_at: nil)

      build = build.parent
    end
    false
  end

  # The Mini's sessions that aren't building anything: an audit's turn, a
  # quick question, a Claude conversation. The builds' own steps are
  # BuildAlerts', which this repaints too.
  def refresh_chip!(user)
    BuildAlerts.refresh!(user)
    working = sessions.select { |session| session["working"] }
    builds = FeatureBuild.where(id: working.pluck("build_id").compact).index_by(&:id)
    conversations = Conversation.where(id: working.pluck("conversation_id").compact).index_by(&:id)
    kinds = working.map { |session| kind_of(session, conversations, builds) }
    kinds = kinds.select { |kind| LINK_LABELS.key?(kind) }
    name = chip_name(kinds)
    return BackgroundProcess.clear(user: user, key: CHIP_KEY) if name.nil?

    url = Rails.application.routes.url_helpers.system_claude_url
    BackgroundProcess.note(
      user:   user,
      key:    CHIP_KEY,
      name:   name,
      state:  :running,
      source: :mac,
      links:  [{ label: link_label(kinds), url: url }],
    )
  end

  # Every owner of an unfinished build, and everyone still wearing one of the
  # looks, has theirs worked out again.
  def refresh_look!
    owner_ids = FeatureBuild.unfinished.distinct.pluck(:user_id)
    owner_ids |= Omen.status_open.where(key: LOOK_KEYS).distinct.pluck(:user_id)
    User.where(id: owner_ids).find_each { |user| refresh_looks!(user) }
  end

  # Holds each look whose state one of the person's builds is in, and lets go
  # of the rest. Holding an unchanged look again sends nothing.
  def refresh_looks!(user)
    states = look_states(user)
    LOOKS.each do |state, look|
      if states.include?(state)
        Familiar::Omens.hold!(
          user:       user,
          key:        look[:key],
          body:       nil,
          expression: look[:face],
          strength:   look[:strength],
        )
      else
        Familiar::Omens.resolve!(user: user, key: look[:key])
      end
    end
  end

  # The states the person's builds are in, of :building, :asking, :reviewed.
  #
  # A build is working while its session is, and also before the Mini has
  # reported it at all: from the moment it's asked for, and after a change the
  # last report predates, for as long as a report would still hold. An approved PR is the merge queue's to land, so it no
  # longer waits on them.
  def look_states(user)
    builds = FeatureBuild.unfinished.where(user: user).to_a
    return [] if builds.empty?

    listed = sessions.select { |session| session["build_id"] }.index_by { |session| session["build_id"].to_i }
    reported_at = sessions_reported_at
    waiting = pending(user)
    asking = waiting[:questions] | builds.select { |build| build.question.present? && !build.kind_quick? }

    states = []
    states << :asking if asking.any?
    states << :reviewed if (waiting[:prs] - asking).any? { |build| build.approved_at.nil? }
    states << :building if builds.any? { |build|
      session = listed[build.id]
      next session["working"] && session["kind"].to_s == "builder" if session
      next true if build.status_starting?

      build.status_running? && build.updated_at > [reported_at, REPORT_STALE_AFTER.ago].compact.max
    }
    states
  end

  # When the Mini last reported its sessions, while that report still holds.
  def sessions_reported_at(machine: :mini)
    stored = DataStorage[storage_key(machine)].to_h.with_indifferent_access
    at = Time.zone.parse(stored[:reported_at].to_s) if stored[:reported_at].present?
    at if at && at >= REPORT_STALE_AFTER.ago
  end

  # ---- waiting on the owner ----

  # Builds whose PR is open, and builds with no PR yet whose open session has
  # ended its turn: it's asking something, before its plan or partway through
  # the build.
  def pending(user)
    idle = idle_build_ids
    live = FeatureBuild.where(user: user, status: [:starting, :running, :stopped]).where.not(kind: :quick)
    live = live.newest.to_a
    {
      prs:       live.select { |build| build.pr_url.present? },
      questions: live.select { |build| build.pr_url.blank? && idle.include?(build.id) },
    }
  end

  def idle_build_ids
    idle = sessions.select { |session| session["build_id"] && !session["working"] }
    idle.map { |session| session["build_id"].to_i }
  end

  # A build with no PR yet whose session has ended its turn, so is waiting on
  # an answer.
  def asking?(build)
    build.pr_url.blank? && !build.kind_quick? && idle_build_ids.include?(build.id)
  end

  # The builds waiting on them, and the merges in other repos still to pull on
  # the laptop. A handed-off build's own chip already says it is waiting, so it
  # isn't counted twice.
  def pending_count(user)
    waiting = pending(user).values.flatten + FeatureBuild.to_pull.where(user: user).to_a
    waiting.count { |build| !handed_off?(build) }
  end

  # The laptop's checkout of `repo` has these merge commits now
  # (POST /webhooks/familiar/pulls), so there's nothing left to pull for them.
  def pulled!(repo, shas)
    builds = FeatureBuild.to_pull.where(repo: repo, merge_sha: Array(shas)).to_a
    builds.each { |build| build.update!(pulled_at: Time.current) }
    builds.map(&:user).uniq.each { |user| refresh_needs_you!(user) }
    builds
  end

  # Where a build has got to, in the words the pages show it in. `live` is the
  # Mini's report for it, when it's listed. Once it has a PR, its place in the
  # merge queue says more than the session does, except while merging.
  def stage(build, live)
    return "merged, to pull" if build.merge_sha && !build.lands? && build.pulled_at.nil?
    return build.status.humanize.downcase if build.status_failed? || build.status_finished?
    return (live["working"] ? "working" : "answered") if live && build.kind_quick?
    return pr_stage(build, live) if build.pr_url.present?
    return (build.planned_at ? "building" : "planning") if live&.dig("working")

    live ? "waiting on you" : build.status.humanize.downcase
  end

  def pr_stage(build, live)
    queue = MergeQueue.state(build)
    return "merging" if queue == :landing
    return "working" if live&.dig("working")
    return "held" if queue == :held
    return "approved" if queue == :approved

    "PR open"
  end

  # The build alerts, and the looks their pet wears for what waits on them:
  # every change to a build that might move either comes through here.
  def refresh_needs_you!(user)
    return if user.nil?

    refresh_looks!(user)
    BuildAlerts.refresh!(user)
  end
end
