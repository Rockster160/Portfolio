class ByteController < ApplicationController
  BOARD_PRESSES = %w[
    press_board_button
    press_board_task
    check_board_list_item
    uncheck_board_list_item
  ].freeze

  before_action :authorize_user, except: [:csrf, :manifest, :board_manifest]
  before_action :authorize_owner, except: [:csrf, :manifest, :board_manifest]
  helper_method :byte_device

  MONITOR_CHANNEL = :byte
  # Page size for both the initial render and paginated back-scroll.
  # Matches the client's localStorage cap so a cold-open fetch fills it
  # exactly. `?limit=` can override up to MAX_LIMIT for larger bootstraps.
  HISTORY_LIMIT = 50
  MAX_LIMIT     = 200

  BOARD_ALL_TAG = ByteConversation::BOARD_ALL_TAG

  def show
    load_thread
  end

  # The wall-tablet view: the pet at full size with the routines pinned to the
  # Quick grid as buttons underneath, and none of the chrome. Same page, same
  # socket, same everything — `@kiosk` only decides what's on screen, so a
  # routine tapped here goes through the identical path a tap in the popover
  # does.
  #
  # Buddy-only, since there is no keyboard here and a claude/bash thread is
  # nothing BUT typing. Which Buddy is whichever one the pinned thread wears —
  # set it from the screen itself, and the character, name, palette and persona
  # all move together.
  def kiosk
    @kiosk = true
    load_thread(only_buddy: true, prefer: current_user.byte_conversations.kiosk.pick(:id))
    @routines = current_user.buddy_routines.for_kiosk.to_a
    render :show
  end

  # The chore board: the kiosk's surface with one group of chores on it as big
  # circles, instead of the routine pad.
  #
  # /board — the index of the boards you have: a card per board (its pet + name)
  # with the groups it watches below, each opening its wall. A board is its own
  # kind of thread (metadata "board"), so it stays out of the chat drawer and
  # off the path anything self-initiated takes.
  def board_index
    @boards = ByteConversation.accessible_boards_for(current_user).ordered.to_a
    render :board_index
  end

  # POST /board — make a new board and open it. Flagged from birth, so it is
  # never a chat-drawer row; its groups are chosen on the board itself.
  def create_board
    convo = current_user.byte_conversations.create!(
      mode:            :buddy,
      name:            params[:name].to_s.strip.presence,
      last_message_at: Time.current,
      metadata:        { "board" => true },
    )
    redirect_to byte_board_thread_path(convo)
  end

  # GET /board/:id — one board's wall: the kiosk's chrome-less surface with a pad
  # of chore/routine/credit circles instead of the routine pad. `@board` decides
  # what sits below the pet. Which chores is the THREAD's business (its
  # chore_tags), so the same board opens the same on a phone and on the wall.
  # Loaded directly rather than through load_thread, because a board is kept out
  # of that list. Buddy-only, like the kiosk — there is no composer.
  def board
    convo = ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    return redirect_to byte_board_path if convo.nil?

    @kiosk = true
    @board = true
    @conversation  = convo
    @conversations = [convo]
    @messages      = convo.visible_messages.chronological.last(HISTORY_LIMIT)
    @board_tags = convo.chore_tags
    @board_day = ChoreDay.current(convo.user)
    @board_items_json = board_items_for(convo)
    # The face it opens on, including a hot chore it is dreaming of this half
    # hour: the script makes the same draw, so nothing flips once it runs.
    chore_dream = convo.chore_dreams? && Buddy::BoardDream.pick(
      @board_items_json,
      convo.id,
      pace:         convo.dream_pace,
      utc_offset:   Time.current.in_time_zone(convo.user.timezone).utc_offset / 60,
      dismissed_at: convo.dream_dismissed_at,
    ).present?
    @board_held_face = Buddy::BoardFace.showing(convo, chore_dream:)
    # Only the owner configures a board, so the settings the picker offers are
    # theirs alone; a member looking at a shared board gets the pad, not the
    # knobs. board_assignees is nil until it's been set, which the picker shows
    # as "just me".
    @board_owned = convo.user_id == current_user.id
    if @board_owned
      @board_doer = board_doer_value(convo)
      @board_members_options = household_member_options
      @board_member_ids = board_assignees(convo) || [convo.user_id]
      @board_list_options = convo.user.lists.order(:name).pluck(:id, :name)
    end
    render :show
  end

  # GET /:theme.webmanifest and /:theme_kiosk.webmanifest — a pet's install
  # manifests, built from its companion class. Served without a session for
  # the same reason as #board_manifest: a browser fetches a manifest with no
  # cookies. Nothing in one is private.
  def manifest
    theme = params[:manifest].delete_suffix("_kiosk")
    return head(:not_found) unless Buddy::Companion.all.key?(theme.to_sym)

    render json: Buddy::Manifest.for(theme, kiosk: params[:manifest].end_with?("_kiosk")),
      content_type: "application/manifest+json"
  end

  # GET /board/:conversation_id/manifest.webmanifest — a board's OWN install
  # manifest. Added to a home screen, a board has to come back to THAT board
  # wearing THAT board's pet — the shared per-theme kiosk manifest it used to
  # borrow opened the routine pad (/kiosk) and installed every board under one
  # icon. Generated from the board's live buddy_theme, so re-theming the board
  # re-skins the installed icon the next time it is added. Mirrors
  # TimersController#page_manifest.
  #
  # Served without a session: a browser fetches a manifest with no cookies, so
  # behind the login it was a redirect to /login, and iOS, finding no manifest,
  # saved a bookmark instead of an app. The page links it with a signed `key`,
  # which is what stands in for the session - an id alone opens nothing.
  def board_manifest
    convo = ByteConversation.find_signed(params[:key].to_s, purpose: :board_manifest)
    return head(:not_found) if convo.nil? || convo.id != params[:conversation_id].to_i || !convo.board?

    theme = convo.buddy_theme.to_s
    chrome = Buddy::Themes.for(theme)
    # Installed under the pet it wears, the way every Byte app is; the board's
    # own name stays the tab title and the description.
    label = convo.buddy_name
    path = byte_board_thread_path(convo)

    render json: {
      short_name:       label.truncate(12),
      name:             label,
      icons:            [
        { src: "/#{theme}_favicon/web-app-manifest-192x192.png", sizes: "192x192", type: "image/png", purpose: "maskable" },
        { src: "/#{theme}_favicon/web-app-manifest-512x512.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
      ],
      id:               "byte-board-#{convo.id}",
      start_url:        "#{path}?source=pwa",
      scope:            "/",
      background_color: chrome[:color],
      display:          :standalone,
      orientation:      :any,
      theme_color:      chrome[:color],
      description:      "Board: #{convo.display_name}",
    }, content_type: "application/manifest+json"
  end

  # GET /byte/board/items — the board's live set for a thread: the chores of its
  # group AND the triggers (routines) of its group, merged and ordered. The
  # client's resync hits this rather than /chores/sync, because /chores/sync
  # knows nothing about triggers and would drop them from the board every time.
  def board_items
    convo = ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    @board_day = ChoreDay.current(convo.user)
    render json: { items: board_items_for(convo) }
  end

  # GET /byte/version — the shell version a fresh page would carry. A wall
  # screen asks after its socket comes back (a deploy restarts the server) and
  # reloads itself when its own page is older.
  def version
    render json: { version: ByteShellVersion.current }
  end

  # GET /byte/board/tags — every group a board can be pointed at. The union of
  # the household's chore tags, the viewer's routine tags and the groups their
  # broadcasts are aimed at, so a group that holds only triggers or only a feed
  # is offered just the same as one that holds only chores.
  def board_tags
    render json: { tags: board_tag_names }
  end

  # GET /byte/board/buttons?tag= — the credit buttons for a group, plus the
  # options the settings form needs (household chores and members). Household
  # scope: a shared board's buttons belong to the house, not to one person.
  def board_buttons
    tags = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    buttons = tags.any? ? board_credit_buttons.for_board(tags) : board_credit_buttons.none

    render json: {
      buttons: buttons.map { |b| credit_button_wire(b) },
      chores:  household_chore_options,
      members: household_member_options,
      # A new button credits YOU by default - the common case is marking your own
      # work, and crediting someone else is the deliberate exception.
      me:      current_user.id,
    }
  end

  # POST /byte/board/buttons — make a credit button.
  def create_board_button
    return head(:unprocessable_entity) if current_user.chore_household_id.nil?

    button = ChoreCreditButton.new(
      credit_button_params.merge(
        chore_household_id: current_user.chore_household_id,
        created_by_user:    current_user,
      ),
    )

    if button.save
      render json: credit_button_wire(button), status: :created
    else
      render json: { errors: button.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # PATCH /byte/board/buttons/:id
  def update_board_button
    button = board_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.assign_attributes(credit_button_params)

    if button.save
      render json: credit_button_wire(button)
    else
      render json: { errors: button.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # DELETE /byte/board/buttons/:id
  def delete_board_button
    button = board_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.destroy!
    head :no_content
  end

  # POST /byte/board/buttons/:id/press — the press. Marks the button's chore done
  # and CREDITS its chosen member (pebbles, streak and that person's automations
  # land on them), recorded_by whoever actually tapped. Answers with the fresh
  # chore so a board can update that chore's own circle if it's also on screen.
  #
  # Deliberately touches nothing about the thread it came from — no pin, no
  # primary, no theme — so pressing a button on one Buddy's board never disturbs
  # which Buddy is anyone's main one.
  def press_board_button
    button = board_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    chore = button.chore
    return head(:unprocessable_entity) if chore.nil? || chore.archived?

    Interaction.current&.describe(chore.name)

    # A button for whoever did it asks the board's owner, the way a chore pressed
    # on that board does; on a board set to the person who uses it, it credits
    # them; anywhere else it credits whoever pressed it.
    #
    # A board sends its presses from a queue, so one made offline arrives late
    # carrying when it happened, and one whose answer was lost arrives twice
    # with the same mutation id - credited once, at the time it was pressed.
    at = board_press_time(params[:client_completed_at])
    mutation_id = params[:client_mutation_id].presence
    repeat = mutation_id && ChoreCompletion.exists?(client_mutation_id: mutation_id)
    credited = button.credit_user
    board = ByteConversation.asking_board_for(current_user, params[:board_id]) if credited.nil? && !repeat
    asked = board && ChoreWhoDidIt.ask!(board.user, chore, at: at)
    unless asked || repeat
      credited ||= ByteConversation.accessible_boards_for(current_user).find_by(id: params[:board_id])&.doer
      credited ||= current_user
      result = ChoreCompleter.new(chore, credited, at: at, recorded_by: current_user).call
      result.completion&.update_column(:client_mutation_id, mutation_id) if mutation_id
    end

    ctx = ChoreSerializerContext.for_user(current_user, day: ChoreDay.current(current_user))
    render json: {
      chore:    ChoreSerializer.new(chore, viewer: current_user, ctx: ctx).as_json,
      credited: credited&.username,
    }
  end

  # GET /byte/board/task_buttons?tags= — the board owner's task buttons for its
  # groups, and the tasks one can be pointed at (searched in the picker). A
  # function task wants arguments a press can't give, so it isn't offered.
  def board_task_buttons
    tags = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    buttons = tags.any? ? current_user.board_task_buttons.for_board(tags).includes(:task) : []
    tasks = current_user.accessible_tasks.active.to_a.reject(&:function?).sort_by { |t| t.name.to_s.downcase }

    render json: {
      buttons: buttons.map { |b| task_button_wire(b) },
      tasks:   tasks.map { |t| { id: t.id, name: t.name, monitor: t.monitor } },
    }
  end

  # POST /byte/board/task_buttons — a button that runs a task.
  def create_board_task_button
    button = current_user.board_task_buttons.new
    save_task_button(button, status: :created)
  end

  # PATCH /byte/board/task_buttons/:id
  def update_board_task_button
    button = current_user.board_task_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    save_task_button(button)
  end

  # DELETE /byte/board/task_buttons/:id
  def delete_board_task_button
    button = current_user.board_task_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.destroy!
    announce_board_change
    head :no_content
  end

  # POST /byte/board/task_buttons/order — the buttons in the order they were
  # dragged into. Only the owner's own buttons move; any not named keep theirs.
  def order_board_task_buttons
    ids = Array(params[:ids]).map(&:to_i)
    buttons = current_user.board_task_buttons.where(id: ids).index_by(&:id)
    BoardTaskButton.transaction {
      ids.each_with_index { |id, index| buttons[id]&.update!(sort_order: index) }
    }
    announce_board_change
    head :no_content
  end

  # POST /byte/board/tasks/:id/press — run a task button's Jil task, the way
  # tapping it on its own page does: with `execute: true` in its input, as the
  # task's own owner (so a shared task keeps the right account's reach). The run
  # is async — the board button is a fire-and-forget control, and the task posts
  # its own feedback (the rings, a monitor relabel, a sound) through the board's
  # live feeds, not through this response.
  def press_board_task
    button = board_task_buttons_scope.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    task = button.task
    return head(:unprocessable_entity) if task.nil?

    # Runs as the task's own owner (a shared button is a household member's, and
    # it keeps that account's reach), while auth_id records the person who
    # actually tapped — the same split the whole board uses. `board_id` is the
    # board it was pressed on, so a timer the task starts shows there.
    board = ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    ::Jil::Executor.async_call(
      task.user, task.code, { "execute" => true, "board_id" => board&.id }.compact,
      task: task, auth: :run, auth_id: current_user.id
    )
    head :ok
  end

  # PATCH /byte/board/tag — which group of chores this thread's board watches.
  # Its own action rather than a key in #update_conversation's merged bag so
  # that a tag is checked against what the household actually files things
  # under before it is stored: a typo'd tag is a board that is permanently
  # empty, and nothing on the screen would say why.
  def set_board_tag
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    # Accepts the full set the board should watch (`tags`), and a lone `tag` still
    # for anything that speaks the old single-group language.
    wanted = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    # A group the board already watches stays settable, even one nothing has
    # been sent to since.
    known = board_tag_names | convo.chore_tags
    unknown = wanted.reject { |t| known.any? { |k| k.casecmp?(t) } }
    if unknown.any?
      return render(json: { error: "unknown_tag", tags: known }, status: :unprocessable_entity)
    end

    convo.chore_tags = wanted
    convo.save!
    # Tell every open copy of this board the watched set changed, so the other
    # one on the wall (or a phone looking at the same board) re-scopes its chores,
    # rings, sounds and alerts live instead of drifting until a reload.
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, chore_tags: convo.chore_tags }
  end

  # POST /byte/board/hidden — the search for what this board keeps off (see
  # Chore.board_hidden). A search that can't be read is refused with the reason
  # rather than stored, since it would hide nothing and say nothing about why.
  def set_board_hidden
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    filter = params[:filter].to_s.strip
    problems = Chore.board_hidden_terms(filter).flat_map { |term|
      Chore.query(term)
      Chore.search_notes.map { |note| "#{term}: #{note}" }
    }
    return render(json: { error: problems.join("; ") }, status: :unprocessable_entity) if problems.any?

    convo.hidden_chore_filter = filter
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, hidden_filter: convo.hidden_chore_filter }
  end

  # POST /byte/board/shared — open a board to the household, or close it again.
  # Scoped to the viewer's OWN boards, so only the owner manages sharing: a
  # member looking at a shared board carries no control to un-share it. Broadcasts
  # like the tag change so an open index redraws the badge live.
  def set_board_shared
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    shared = ActiveModel::Type::Boolean.new.cast(params[:shared])
    convo.metadata = convo.metadata.to_h.merge("shared" => shared)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, shared: convo.shared? }
  end

  # POST /byte/board/chore_dreams — whether the board's pet dreams of its hot
  # chores now and then, and at what pace (Buddy::BoardDream): how often it
  # draws, the chance a draw shows nothing, the rest after a dream and its
  # quiet hours (a blank hour clears them). Each is optional. Owner-only like
  # sharing; broadcast so every open copy of the board follows.
  def set_board_chore_dreams
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    changes = {}
    changes["chore_dreams"] = ActiveModel::Type::Boolean.new.cast(params[:on]) if params.key?(:on)
    ByteConversation::DREAM_PACE_KEYS.each do |name, (key, allowed)|
      next unless params.key?(name)

      value = params[name].presence&.to_i
      quiet = name.to_s.start_with?("quiet")
      return head(:unprocessable_entity) unless allowed.include?(value) || (quiet && value.nil?)

      changes[key] = value
    end
    convo.metadata = convo.metadata.to_h.merge(changes)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, chore_dreams: convo.chore_dreams?, pace: convo.dream_pace }
  end

  # POST /byte/board/list — connect one of the owner's lists to the board (a
  # blank list disconnects it), and set when checked items leave and which
  # items count as high and very high (Buddy::BoardList). Owner-only.
  def set_board_list
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    Buddy::BoardList.save!(
      convo,
      list_id:     params[:list_id],
      clear_after: params[:clear_after],
      very_high:   params[:very_high],
      high:        params[:high],
    )
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, list: Buddy::BoardList.wire(convo) }
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  # POST /byte/board/list_items/:id/check — a press on a list circle: checks the
  # item off its list, as of when it was pressed. DELETE puts it back. Anyone
  # who can open the board, on the item of the list that board shows.
  def check_board_list_item
    convo, item = board_list_item
    return head(:not_found) if item.nil?

    Interaction.current&.describe("check off #{item.name}")
    unless item.deleted?
      item.update!(deleted_at: board_pressed_at(params[:client_checked_at]))
      item.notify_jil(:removed)
    end
    render json: { item: Buddy::BoardList.item_wire(convo, item) }
  end

  def uncheck_board_list_item
    convo, item = board_list_item
    return head(:not_found) if item.nil?

    Interaction.current&.describe("put back #{item.name}")
    if item.deleted?
      item.update!(deleted_at: nil)
      item.notify_jil(:added)
    end
    render json: { item: Buddy::BoardList.item_wire(convo, item) }
  end

  # POST /byte/buddy/pat — the pet was tapped (Buddy::Pat). Any Buddy thread of
  # the viewer's own, or a board they may open: a household member tapping a
  # shared board's pet gets the same laugh, and puts its dream away for
  # everyone looking at it.
  def pat_buddy
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    convo ||= ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    render json: Buddy::Pat.call(convo)
  end

  # POST /byte/board/doer — who a chore pressed on this board is done by:
  # `doer` is a household member's id (the person who uses the board), "ask"
  # (nobody yet, and the owner is asked who it was), or blank for whoever's
  # signed in. Owner-only, broadcast like the other switches.
  def set_board_doer
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    ask = params[:doer].to_s == "ask"
    id = params[:doer].to_i
    return head(:unprocessable_entity) if id.nonzero? && current_user.chore_household_user_ids.exclude?(id)

    convo.metadata = convo.metadata.to_h.merge("ask_who" => ask, "doer_id" => id.nonzero?)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, doer: board_doer_value(convo) }
  end

  # POST /byte/board/pins — the chores pinned to this board, as the full ordered
  # set. Owner-only like the other knobs; a chore the owner can't see is
  # dropped rather than stored.
  def set_board_pins
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    convo.pinned_chore_ids = Array(params[:chore_ids])
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, chore_ids: convo.pinned_chore_ids }
  end

  # POST /byte/board/members — which household members' chores this board shows.
  # Owner-only (own boards), ids confined to the household, broadcast like the
  # tag change so the board re-scopes its chores live. An empty set is valid: the
  # board then shows only the general household chores.
  def set_board_members
    convo = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    wanted = Array(params[:member_ids]).map(&:to_i).uniq & current_user.chore_household_user_ids
    convo.metadata = convo.metadata.to_h.merge("board_members" => wanted)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, member_ids: wanted }
  end

  # POST /byte/chore_cheer — the small encouraging line over a chore just
  # ticked off on a board, and the face that goes with it.
  #
  # Its own call rather than something the completion returns, so the chores
  # controller stays ignorant of Buddy and a cheer that fails cannot cost a
  # completion. No model turn: this is a canned line in the pet's own register
  # (Buddy::VoiceLines), which is what "nothing big or fancy" asks for, and the
  # face moves FIRST so the expression is there as the words land - the same
  # ordering Buddy::Routines#run! uses.
  def chore_cheer
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    kind = params[:kind].to_s == "wake" ? :wake_yawn : :chore_done
    chore = current_user.accessible_chores.find_by(id: params[:chore_id])
    # The SHORT name when it has one: these land on a wall in one line, and
    # the short name is what the circle the person just pressed says.
    said = chore && (chore.short_name.presence || chore.name)
    line = Buddy::VoiceLines.pick(
      convo.buddy_theme, kind,
      avoid: convo.buddy_expression, name: said.to_s
    )
    Buddy::ExpressionState.wear(convo, line[:mood]) if line[:mood]
    render json: { say: line[:text], mood: line[:mood] }
  end

  # Point the wall at a thread. Its own action rather than a metadata write
  # through #update_conversation, because setting one is also unsetting
  # whichever was pinned before — one write, one fact.
  def pin_kiosk_conversation
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    ByteConversation.pin_kiosk!(convo)
    render json: convo.as_wire
  end

  # Point everything self-initiated at a thread. Its own action rather than a
  # metadata write through #update_conversation for the same reason the kiosk
  # pin is: setting one is also unsetting whichever was marked before, and that
  # has to be one write of one fact.
  def pin_primary_conversation
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    # Read BEFORE the write, because pin_primary! is what clears the old flag —
    # asking afterwards always answers false.
    previous   = ByteConversation.primary_for(current_user)
    was_marked = previous&.primary?
    ByteConversation.pin_primary!(convo)

    # The one that LOST it needs a broadcast too, or a second device keeps
    # showing the marker on a thread that no longer carries the flag. Skipped
    # when the previous holder was only the DEFAULT: nothing was written to it,
    # so its own wire payload is unchanged and the resolved id rides along on
    # the new one's broadcast.
    broadcast_convo_change(convo, :updated)
    broadcast_convo_change(previous.reload, :updated) if was_marked && previous.id != convo.id

    render json: convo.as_wire
  end

  def create_message
    body = params[:body].to_s.strip
    # Signed ids for images the client already pushed to /byte/uploads. An
    # image with no caption is a valid send, so a blank body is only rejected
    # when there are no attachments either.
    attachment_signed_ids = Array(params[:attachment_signed_ids]).map(&:to_s).compact_blank
    return head(:bad_request) if body.empty? && attachment_signed_ids.empty?

    conversation = resolve_conversation
    return head(:not_found) if conversation.nil?

    # Slash commands that mutate the *conversation itself* (rename, archive)
    # never leave Rails — no user outbound bubble is created, and the
    # response is a system-kind inbound acknowledgement. Everything else
    # (/sessions, /switch, /adopt, /watch, /pwd, ...) falls through to
    # the Mac via the normal message pipeline.
    # Accept either "/" or "." as the slash-command prefix. Both feel
    # natural on mobile (period is closer to the space bar than slash);
    # the dispatcher strips whichever one was used. A command has no bubble to
    # hang an image on, so an attachment sent alongside one is dropped, except
    # by `/feature`, which keeps it on its request and hands it to the build. A blob left behind is
    # ActiveStorageSweepWorker's problem.
    #
    # A "." only counts as a slash command for a verb we know — in a Buddy
    # thread everything else after one is for Jarvis, and ByteMessageIntake owns
    # that split so the Mac CLI reaches the same answer without coming through
    # here. Elsewhere Jarvis is reached by name, with `/j`.
    handled = (
      if ByteMessageIntake.slash_command?(body)
        handle_rails_slash_command(conversation, body, attachment_signed_ids: attachment_signed_ids)
      end
    )
    if handled
      return render(json: handled.as_wire, status: :ok)
    end

    metadata = {
      source: params[:source].to_s.presence || "web",
    }
    # `local_id` (UUID minted by the client before the outbound queue
    # entry was written) travels round-trip so the client can upgrade
    # its queued bubble to the server-assigned id after this response
    # instead of leaving a duplicate.
    local_id = params[:local_id].to_s.presence
    metadata[:local_id] = local_id if local_id

    incoming_meta = (params[:metadata] || {}).to_unsafe_h rescue {}
    metadata.merge!(incoming_meta.symbolize_keys.except(:source, :local_id, :reply_to, :device))
    # Which device sent it, so a tool acting on "make the text smaller" changes
    # the screen they said it on (see Buddy::Tools set_font_size).
    metadata[:device] = byte_device

    # Which message this is a reply to, if they long-pressed one. It rides in
    # `metadata` so the offline queue carries it through a reload for free, but
    # it is lifted OUT of the merge above: what ends up stored is the resolved
    # quote block ByteMessageIntake stamps, not a bare client-supplied id.
    # The client sends the whole descriptor - id, author, excerpt - because its
    # optimistic bubble has to draw the quote before any echo comes back. Only
    # the id is taken: the rest is client-controlled, and what gets stored is
    # the block ByteMessageIntake builds by reading the row itself.
    reply_to = reply_to_param(incoming_meta)

    # Prefer the client-typed timestamp for `created_at` so a burst of
    # rapid sends stays in the user's typing order even when the network
    # delivers them to the server out of order. Fallback to Time.current
    # for callers that don't send one (or garbage).
    created = client_ts_from(params[:client_ts]) || Time.current

    # The stash capture, the timer fast path, the sleep queue and the dispatch
    # all live in ByteMessageIntake so the Mac CLI (/webhooks/byte/say) puts a
    # message in by exactly the same door.
    message = ByteMessageIntake.call(
      user:                  current_user,
      conversation:          conversation,
      body:                  body,
      metadata:              metadata,
      created_at:            created,
      attachment_signed_ids: attachment_signed_ids,
      reply_to:              reply_to,
    )
    return head(:bad_request) if message.nil?

    render json: message.as_wire, status: :created
  end

  # Two-phase image send, phase one: the client POSTs each picked/pasted/dropped
  # image here (multipart) BEFORE the message send. We stash it as a loose
  # ActiveStorage blob and hand back a signed id; the subsequent JSON
  # create_message carries those ids in `attachment_signed_ids`, which keeps the
  # offline outbound queue a plain-JSON contract (signed ids are strings; File
  # objects don't survive localStorage). The blob stays unattached until a
  # message claims it — a picked-then-removed image, or a send that's abandoned
  # or fails, leaves one behind, and ActiveStorageSweepWorker reclaims those.
  def uploads
    images = ByteImageIntake.call(params[:files])
    return render(json: { error: images.error }, status: :unprocessable_entity) unless images.ok?

    render json: { attachments: images.blobs.map { |b| blob_wire(b) } }, status: :created
  end

  # Paginated history.
  #   (no params)               → latest HISTORY_LIMIT messages (chronological)
  #   ?conversation_id=<n>      → filter to a single conversation (default: primary)
  #   ?before=<id>              → previous HISTORY_LIMIT messages older than <id>
  #   ?limit=<n>                → override page size, capped at MAX_LIMIT
  def messages
    conversation = resolve_conversation(missing_ok: true)
    return render(json: { messages: [], has_more: false }) if conversation.nil?

    before = params[:before].to_i if params[:before].present?
    limit  = params[:limit].to_i
    limit  = HISTORY_LIMIT if limit <= 0
    limit  = [limit, MAX_LIMIT].min

    scope = conversation.visible_messages
    scope = scope.where(id: ...before) if before&.positive?

    page = scope.chronological.last(limit)
    oldest_id = page.first&.id
    has_more  = oldest_id ? conversation.visible_messages.exists?(["id < ?", oldest_id]) : false

    render json: {
      conversation_id: conversation.id,
      # Addressed to the thread being READ, not the thread that owns the row —
      # a shared message belongs to someone else's conversation and the client
      # would drop a frame naming one it can't see.
      messages:        page.map { |m| m.as_wire(conversation_id: conversation.id) },
      has_more:        has_more,
      oldest_id:       oldest_id,
    }
  end

  # Cancel a message the user queued while Buddy was asleep, before it
  # drains. Only :queued messages are cancellable — anything already
  # dispatched (sent/delivered) is out of the user's hands.
  def delete_message
    message = current_user.byte_messages.find_by(id: params[:id])
    return head(:not_found) if message.nil?
    return head(:unprocessable_entity) unless message.queued?

    conversation_id = message.byte_conversation_id
    message.destroy!
    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message_deleted, message_id: params[:id].to_i, byte_conversation_id: conversation_id },
    })
    head :no_content
  end

  # "This reply was wrong" from the message's own long-press menu, filed onto
  # the Todo list so it's in the same place as everything else waiting to be
  # looked at.
  #
  # The body is re-read from the record rather than trusted from the client.
  # The bubble carries `data-full-body`, which is what the menu would otherwise
  # have to hand, and a report whose quoted text can be edited by the thing
  # being reported is worth nothing.
  REPORT_LIST     = "Todo".freeze
  REPORT_BODY_CAP = 100

  def report_message
    message = current_user.byte_messages.find_by(id: params[:id])
    return render(json: { errors: ["that message isn't yours"] }, status: :not_found) if message.nil?

    # `ilike` is case-insensitive and exact (no wildcards), so this is "Todo" /
    # "TODO" / "ToDo" and not "Code TODO" or "To-do". Ordered because `take` on
    # an unordered relation is whatever Postgres feels like: if a second one is
    # ever made, reports should keep landing on the original rather than
    # alternating between two lists nobody is watching both of.
    list = User.me.lists.ilike(name: REPORT_LIST).order(:id).first
    return render(json: { errors: ["no #{REPORT_LIST} list to file it on"] }, status: :unprocessable_entity) if list.nil?

    list.list_items.add(report_line(message))
    render json: { ok: true, list: list.name }
  end

  # Send it again, after it failed.
  #
  # Only YOUR OWN message, and only one that actually failed — a delivered
  # message re-sent would be a second copy of something already answered, and a
  # queued one is going out on its own.
  #
  # It runs the ordinary intake dispatch, which means it fails again straight
  # away while the outage is still up. That's deliberate: the alternative is a
  # retry that looks like it worked, and the reply never coming is a worse way
  # to learn nothing has changed. `Buddy::Outage.retry!` is the thing that
  # actually re-tests the provider, and it's one tap away in Slack.
  def retry_message
    message = current_user.byte_messages.find_by(id: params[:id])
    return render(json: { errors: ["that message isn't yours"] }, status: :not_found) if message.nil?
    return render(json: { errors: ["that one didn't fail"] }, status: :unprocessable_entity) unless message.failed?
    return render(json: { errors: ["that's not yours to send"] }, status: :unprocessable_entity) unless message.outbound?

    message.update!(state: :pending, metadata: message.metadata.to_h.except("failure"))
    ByteMessageIntake.redispatch!(message)

    render json: { ok: true, message: message.reload.as_wire }
  end

  # A spoken message taken back because they kept talking: the client sends it
  # again with the new words on the end. `withdrawn: false` means Buddy had
  # already acted on it, and the new words go as a message of their own.
  def withdraw_message
    message = current_user.byte_messages.outbound.find_by(id: params[:id])
    return render(json: { withdrawn: false }, status: :not_found) if message.nil?

    render json: { withdrawn: Buddy::Withdrawal.withdraw!(message) }
  end

  # One of the hands-free settings: a phrase list or the pause length.
  def voice
    return head(:forbidden) unless current_user&.byte_access?

    current_user.set_byte_voice(params[:kind], params[:value])
    current_user.save!
    render json: { voice: current_user.byte_voice }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  # Notes taken out loud in a hands-free session (Buddy::VoiceNotes): a line
  # added as it's said, the last one taken back, or the notes ended and sent
  # off to be summarized. Found by the session's id after the first line.
  #
  # A line is never turned away for its thread: one sent late, after the
  # thread was archived or deleted, goes to their primary Buddy thread instead,
  # so what was said is kept somewhere they'll see it.
  def voice_notes
    session = params[:session].to_s
    return head(:unprocessable_entity) if session.blank?

    case params[:verb].to_sym
    when :add
      convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
      convo ||= ByteConversation.primary_for(current_user)
      return head(:not_found) if convo.nil?

      message = Buddy::VoiceNotes.add!(
        user:         current_user,
        conversation: convo,
        session:      session,
        text:         params[:text],
        runs:         params.permit(runs: [:speaker, :text])[:runs]&.map(&:to_h),
        style:        params[:style],
        id:           params[:line],
        at:           params[:at],
        partial:      params[:partial].to_s == "true",
      )
      render json: { id: message&.id }
    when :undo
      render json: { removed: Buddy::VoiceNotes.undo!(user: current_user, session:) }
    when :finish
      message = Buddy::VoiceNotes.finish!(user: current_user, session:)
      render json: { summarizing: message.present? && Buddy::VoiceNotes.lines_of(message).any? }
    end
  end

  # The notes a summary was written from, line by line, for its "Raw notes"
  # button.
  def voice_notes_raw
    message = current_user.byte_messages.find_by(id: params[:id])
    return head(:not_found) unless Buddy::VoiceNotes.notes?(message)

    audio = VoiceNoteAudio.for_notes(message).with_attached_file.select { |piece| piece.file.attached? }
    render json: {
      lines:     Buddy::VoiceNotes::Lines.raw(message),
      recording: Buddy::VoiceNotes::Recording.raw(message),
      audio:     audio.map { |piece|
        {
          url:        rails_blob_path(piece.file, disposition: :inline),
          started_at: piece.started_at.iso8601(3),
          duration:   piece.duration,
        }
      },
    }
  end

  # A tapback on any message in your own thread — theirs, yours, Buddy's, a tool
  # receipt. Toggling: the same one again takes it back off. Owning the message
  # is the whole gate. Where the message is half of a relay, both copies are
  # written and both owners broadcast, so it lands on the other person's screen
  # the same way the message did; everything else is one row and stays local.
  #
  # Deliberately inert beyond that — no turn is dispatched and Buddy is told
  # nothing, so reacting to something it said doesn't make it answer.
  def react_message
    message = current_user.byte_messages.find_by(id: params[:id])
    return render(json: { errors: ["that message isn't yours"] }, status: :not_found) if message.nil?

    unless Buddy::Reactions.allowed?(params[:emoji], user: current_user)
      return render(json: { errors: ["that isn't something you can react with"] }, status: :unprocessable_entity)
    end

    reactions = Buddy::Reactions.react!(message: message, user: current_user, emoji: params[:emoji])
    # The row they pick from is most-recently-used, so it has just changed.
    render json: { ok: true, reactions: reactions, recents: Buddy::Reactions.recents_for(current_user.reload) }
  end

  # ---------- conversation management ----------

  def list_conversations
    convos = current_user.byte_conversations.active.not_board.ordered.to_a
    render json: {
      conversations: convos.map(&:as_wire),
      # An eval thread is listed but never landed on — a `bx rails buddy:eval` run
      # leaves it newest, and opening the app into it would be a surprise.
      default_id:    (convos.detect { |c| !c.eval? } || ByteConversation.default_for(current_user)).id,
      # RESOLVED, not the raw flag: an unmarked account still has a primary (the
      # first buddy thread), and which one that is takes the whole list to
      # answer. Sending it means the rule lives in one place rather than being
      # re-derived in JavaScript.
      #
      # Answered from the rows already loaded above. This endpoint runs on every
      # open, refresh and reconnect, and `primary_for` would go back to the
      # database for a list that is sitting right there.
      primary_id:    ByteConversation.primary_among(convos)&.id,
    }
  end

  # Directories a claude/bash thread could start in, for the picker on the
  # new-conversation modal. Reported by each Mac and cached (see
  # ByteWorkspaces), so this answers while the Mac is asleep. The list is the
  # one from the Mac the chosen mode runs on, since the other one's repos
  # aren't there.
  def workspaces
    machine = ByteConversation.machine_for(params[:mode])
    limit   = (params[:limit] || 20).to_i.clamp(1, 100)
    render json: {
      paths:       ByteWorkspaces.search(params[:q], machine: machine, limit: limit),
      default:     ByteWorkspaces::DEFAULT,
      reported_at: ByteWorkspaces.reported_at(machine)&.iso8601,
    }
  end

  def create_conversation
    # Buddy-only members can never spin up a claude/bash/jarvis thread.
    mode = buddy_only? ? :buddy : normalized_mode(params[:mode])
    name = params[:name].to_s.strip.presence

    convo = current_user.byte_conversations.create!(
      name:            name,
      mode:            mode,
      last_message_at: Time.current,
      metadata:        starting_cwd(mode),
      **requested_theme(mode),
    )
    broadcast_convo_change(convo, :created)
    # An empty thread with a name on it says nothing about what to ask for, so
    # the pet opens by saying who it is and what this person can hand over.
    # No-ops on every other mode and on any thread that already has a message
    # in it - see Buddy::Intro.
    Buddy::Intro.start!(convo)
    render json: convo.as_wire, status: :created
  end

  # Opening a thread marks it read on every device this person has open.
  #
  # It used to be deliberately local, on the reasoning that a read is a fact
  # about ONE screen. In practice that meant dismissing the same Audit thread on
  # the phone, then the tablet, then the desk browser, and the second and third
  # dismissals said nothing the first one hadn't. One person reading one message
  # is one event.
  #
  # Returns the new totals so the caller can repaint without a second fetch.
  def read_conversation
    convo = current_user.byte_conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    convo.mark_read!
    # The socket reaches only screens that are running. A closed app keeps its
    # badge until it is opened or the next notification carries a new count:
    # a push that only clears it shows nothing, and iOS revokes a subscription
    # for those (see WebPushNotifications.send_to).
    broadcast_convo_read(convo)
    unread_total = ByteConversation.unread_total_for(current_user)
    # A native push CAN be silent, so the phone app is told: the badge drops to
    # the new total and this thread's notifications leave the tray.
    AppConversationReadWorker.perform_async(current_user.id, convo.id) if AppPush.any_for?(current_user, :byte)
    render json: {
      id:           convo.id,
      unread_count: 0,
      unread_total: unread_total,
    }
  end

  def update_conversation
    convo = current_user.byte_conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    attrs = {}
    attrs[:name]     = params[:name].to_s.strip.presence if params.key?(:name)
    attrs[:archived] = ActiveModel::Type::Boolean.new.cast(params[:archived]) if params.key?(:archived)
    # The wall picker sets which companion wears this thread. A known theme only
    # (an unknown one would land the thread on a pet with no art); the reset to a
    # neutral face mirrors the `/buddy <pet>` command, so a switched pet doesn't
    # keep the old one's expression.
    if params.key?(:buddy_theme)
      theme = params[:buddy_theme].to_s.downcase
      if Buddy::Themes.keys.map(&:to_s).include?(theme) && convo.buddy?
        attrs[:buddy_theme]      = theme
        attrs[:buddy_expression] = "neutral"
      end
    end
    if params.key?(:mode)
      new_mode = normalized_mode(params[:mode])
      attrs[:mode] = new_mode if new_mode
    end
    # Metadata merges (never replaces) so other writers' fields survive —
    # e.g. bash cwd stays put when Claude session id is stashed.
    if params.key?(:metadata)
      incoming = (params[:metadata].to_unsafe_h rescue {}).stringify_keys
      attrs[:metadata] = (convo.metadata || {}).merge(incoming)
    end
    convo.update!(attrs) if attrs.any?

    broadcast_convo_change(convo, :updated)
    render json: convo.as_wire
  end

  def archive_conversation
    convo = current_user.byte_conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    convo.update!(archived: true)
    broadcast_convo_change(convo, :archived)
    head :no_content
  end

  # List the Mac's Claude Code sessions for the current conversation's cwd.
  # Powers the "adopt existing session" picker so the user can wire a Byte
  # conversation to an already-running session by name.
  def claude_sessions
    return head(:not_found) unless current_user.me?
    return head(:not_found) unless ByteLocal.respond_to?(:list_claude_sessions)

    convo = resolve_conversation
    return head(:not_found) if convo.nil?

    result = ByteLocal.list_claude_sessions(conversation_id: convo.id, machine: convo.machine)
    render json: { sessions: result || [] }
  end

  # The × on an action card. Put away without an answer, so nothing runs - the
  # card stops waiting at the bottom of the thread and settles into it.
  def dismiss_action
    action = current_user.byte_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action.nil?
    return head(:conflict) unless action.dismiss!

    broadcast_action_message(action)
    render json: action.reload.as_wire
  end

  # A form rebuilding itself as it's shown, or on its refresh button. The
  # repaint goes out on the channel like any other message update.
  def refresh_action
    action = current_user.byte_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action.nil? || action.tool_name != Buddy::FormAction::TOOL_NAME

    message = Buddy::FormAction.refresh!(action)
    return head(:conflict) if message.nil?

    render json: { message: message.as_wire }
  end

  # PWA button tap → records the decision on ByteAction, updates the
  # message state, broadcasts the update, and pings the Mac's decision
  # hook so any waiting Claude Code PreToolUse hook wakes up.
  def respond_action
    action = current_user.byte_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action.nil?

    # Buddy proposal checklists are incremental: each checkbox tap executes
    # that one proposal and leaves the rest live, so the action stays pending
    # across taps instead of being a single all-or-nothing decision. Its own
    # path below; the standard apply_decision! flow (decide once -> decided,
    # cancel the unchecked) is the wrong shape for it.
    return respond_buddy_proposals(action) if action.tool_name == "buddy_proposals"

    # A relayed cross-user question. The tapped option(s) are the recipient's
    # answer; record it and hand it back to the asker's companion.
    return respond_buddy_relay(action) if action.tool_name == "buddy_relay_answer"

    # The reminders management list: tapping × cancels a row's reminder/watch,
    # Undo restores it. Not a decision-recording flow — its own tiny path.
    return respond_buddy_reminders(action) if action.tool_name == Buddy::ReminderList::TOOL_NAME

    # A "which one did you mean" card. The tapped option carries the exact
    # record, so the original call is rebuilt with it and run - no model turn,
    # because the answer was decided the moment they pressed it.
    return respond_buddy_pick(action) if action.tool_name == Buddy::Disambiguation::TOOL_NAME

    # An editable form. Unlike every other shape here, this posts VALUES rather
    # than row ids, so it can't lean on the id-lookup safety the others get for
    # free — Buddy::FormAction rebuilds the field list from the tool and
    # validates against that, never against what the browser sent back.
    return respond_buddy_form(action) if action.tool_name == Buddy::FormAction::TOOL_NAME

    # Buttons a Jil task put under a Buddy message. By id, so a stale or forged
    # value can only ever name a button the message really offered.
    return respond_buddy_message_buttons(action) if action.tool_name == Buddy::MessageButtons::TOOL_NAME

    # Approve on a feature request's card: the same buttons, settled in Rails.
    if action.tool_name == Buddy::FeatureRequests::TOOL_NAME
      return respond_buddy_message_buttons(action, Buddy::FeatureRequests)
    end

    # How to listen to a call the Mac noticed: the answer goes back to it.
    return respond_buddy_message_buttons(action, Buddy::CallAsk) if action.tool_name == Buddy::CallAsk::TOOL_NAME

    return head(:conflict) unless action.pending?

    value = params[:value]
    if action.multi_select
      value = Array(value).map(&:to_s)
    end

    action.apply_decision!(value: value, source: :user)

    if action.byte_message
      MonitorChannel.broadcast_to(current_user, {
        id:      MONITOR_CHANNEL,
        channel: MONITOR_CHANNEL,
        data:    { kind: :message, message: action.byte_message.reload.as_wire },
      })
    end

    # Buddy's checkbox actions are grouped proposals; hand off to the
    # executor which runs each checked tool and posts a receipt bubble.
    if action.tool_name == "buddy_proposals"
      Buddy::ProposalExecutorJob.perform_later(action.id)
    end

    # The button on a work/break card — either "start the next one" or "done
    # early", and TimerCycle reads the decision to tell which. Started HERE
    # rather than on a schedule, so the next block begins when they actually
    # came back to it, and `apply_decision!` above is what makes a second tap
    # impossible, since the action stops being pending.
    Buddy::TimerCycle.tapped!(action) if action.tool_name == Buddy::TimerCycle::TOOL_NAME

    # Again / Done / Skip on a rotation that just rang. Same reasoning as the
    # line above: the answer decides whether another round starts, and the
    # decision recorded above is what makes a second tap impossible.
    Buddy::RotationTimer.tapped!(action) if action.tool_name == Buddy::RotationTimer::TOOL_NAME

    # Fire-and-forget notification to the Mac so a blocked hook can
    # unblock. Silent on failure — the hook will time out and deny.
    #
    # The payload is read HERE, on the request's own connection. The previous
    # `executor.wrap` only released the connection when the block finished, so
    # a thread that read the record and then hung on an unreachable Mac pinned
    # a pooled connection for the whole timeout. Handing the thread plain data
    # means it never checks one out at all.
    decision_payload = ByteLocal.action_decision_payload(action)
    machine          = action.byte_conversation.machine
    Thread.new {
      ByteLocal.notify_action_decision(decision_payload, machine: machine)
    }

    # For Jarvis-mode clarifications, the tap ALSO fires the chosen
    # value as a fresh Jarvis command in the same conversation.
    if action.jarvis?
      chosen = Array(value).first.to_s
      if chosen.present?
        followup = action.byte_conversation.byte_messages.create!(
          user:      current_user,
          direction: :outbound,
          state:     :sent,
          body:      chosen,
          metadata:  { source: :button, action_request_id: action.request_id },
        )
        broadcast(followup)
        ByteJarvisWorker.perform_async(followup.id)
      end
    end

    render json: action.as_wire
  end

  # Incremental checkbox tap on a Buddy proposal checklist. `value` is the id
  # (or ids) the user just checked; the executor runs those and leaves every
  # other row pending. No Mac decision-notify (no blocked hook waits on these)
  # and no destructive apply_decision! — the action stays live until all rows
  # are resolved or it expires. Repeat/overlapping taps are idempotent.
  # One press: record it, show the answer to everyone it settles, then fire the
  # button's trigger.
  # `handler` is what the buttons belong to: it names the button pressed and
  # does what it says.
  def respond_buddy_message_buttons(action, handler=Buddy::MessageButtons)
    return head(:conflict) unless action.pending?

    button = handler.button_for(action, params[:value])
    return head(:unprocessable_entity) if button.nil?
    return head(:conflict) unless action.apply_decision!(value: button["id"], source: :user)

    handler.tapped!(action, button, current_user)
    render json: action.reload.as_wire
  end

  # Submit an editable form. 422 with the reasons rather than a bare 409, because
  # these render under the fields that caused them and the person still has
  # everything they typed on screen to fix.
  def respond_buddy_form(action)
    values = params[:form]
    values = values.permit!.to_h if values.respond_to?(:permit!)
    # `action_key`, not `action` — Rails owns that param. Names which footer
    # button was tapped; blank is the submit.
    result = Buddy::FormAction.submit!(action, values: values, key: params[:action_key])

    return render json: action.reload.as_wire if result[:ok]

    render json: { errors: Array(result[:errors]) }, status: :unprocessable_entity
  end

  def respond_buddy_proposals(action)
    # A list card's rows tick and untick as often as they like, each one
    # settled here rather than in a job so a quick run of taps can't outpace it.
    if params[:toggle].present? && Buddy::ListChecklist.card?(action)
      return head(:conflict) unless action.pending? &&
        (action.expires_at.nil? || action.expires_at.future?)

      checked = ActiveModel::Type::Boolean.new.cast(params[:checked]) == true
      Buddy::ListChecklist.check!(action, params[:toggle].to_i, checked)
      return render json: action.reload.as_wire
    end

    # Uncheck-to-undo on a Level-2 (already-executed) row. Allowed even once the
    # action is decided — undoing a done row isn't gated on pending state.
    if params[:undo].present?
      begin
        Buddy::ProposalExecutor.undo!(action.id, params[:undo].to_i)
      rescue Undo::Blocked
        # The row now carries the reason, and stays ticked.
      end
      return render json: action.reload.as_wire
    end

    # Tapping an EXPIRED row: reissue it as a fresh checklist so the person
    # doesn't have to re-type the request. Allowed regardless of expiry (that's
    # the whole point).
    if params[:redo].present?
      btn = Array(action.buttons).find { |b| b["id"].to_i == params[:redo].to_i }
      Buddy::ProposalBuilder.reissue(user: current_user, conversation: action.byte_conversation, button: btn) if btn
      return render json: action.as_wire
    end

    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    ids = Array(params[:value]).map(&:to_i).reject(&:zero?)
    Buddy::ProposalExecutorJob.perform_later(action.id, ids) if ids.any?

    render json: action.as_wire
  end

  # They picked which record they meant. Idempotent through `apply_decision!`,
  # which stops being pending on the first tap — so a double tap can't run the
  # tool twice.
  def respond_buddy_pick(action)
    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    chosen = Array(params[:value]).first.to_s
    # By VALUE, never by index: the button posts back what it was rendered
    # with, and looking it up here is what keeps a stale card from running
    # something the row no longer says.
    button = Array(action.buttons).find { |b| b["value"].to_s == chosen }
    return head(:unprocessable_entity) if button.nil?

    action.apply_decision!(value: chosen, source: :user)
    Buddy::Disambiguation.chose!(action, button)
    broadcast_action_message(action)

    render json: action.reload.as_wire
  end

  def broadcast_action_message(action)
    return if action.byte_message.nil?

    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message, message: action.byte_message.reload.as_wire },
    })
  end

  # A tap on the reminders management list. `cancel` takes a row off (cancels
  # its reminder/watch), `undo` restores one. Row lookups + record edits happen
  # in Buddy::ReminderList, which re-broadcasts the updated list.
  def respond_buddy_reminders(action)
    if params[:undo].present?
      Buddy::ReminderList.restore!(action, params[:undo].to_i)
    elsif params[:cancel].present?
      Buddy::ReminderList.cancel!(action, params[:cancel].to_i)
    end

    render json: action.reload.as_wire
  end

  # The recipient tapped an answer on a relayed cross-user question. Map the
  # checked option(s) to the answer, record it, and relay it back to whoever
  # asked. Idempotent: a question already answered just re-renders.
  def respond_buddy_relay(action)
    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    ids = Array(params[:value]).map(&:to_i).reject(&:zero?)
    Buddy::CompanionRelay.answer_from_action(action, ids) if ids.any?

    render json: action.as_wire
  end

  # How big the thread's text renders on THIS device (see #byte_device). Kept
  # on the server rather than in localStorage so Buddy can change it too
  # ("make the text bigger"), for the device that asked.
  def font_scale
    return head(:forbidden) unless current_user&.byte_access?

    current_user.set_byte_size(:font_scale, params[:scale], device: byte_device)
    current_user.save!
    render json: { scale: current_user.byte_font_scale(byte_device) }
  end

  # How big the pet is drawn on this device. Same shape as font_scale.
  def pet_scale
    return head(:forbidden) unless current_user&.byte_access?

    current_user.set_byte_size(:pet_scale, params[:scale], device: byte_device)
    current_user.save!
    render json: { scale: current_user.byte_pet_scale(byte_device) }
  end

  # Whether Affirmation is one of the rows in the actions list. Same shape as
  # font_scale and for the same reason: a preference about what Buddy offers
  # belongs to the person rather than to one browser.
  def affirmation_action
    return head(:forbidden) unless current_user&.byte_access?

    current_user.byte_affirmation = params[:on]
    current_user.save!
    render json: { on: current_user.byte_affirmation? }
  end

  # Whether this wall surface rings and shows Buddy's timers, so one screen can
  # be silenced without quieting the chat. A board holds its own switch, which
  # anyone who can open it may flip; the kiosk's is the person's.
  def timer_alerts
    return head(:forbidden) unless current_user&.byte_access?

    surface = params[:surface].to_s
    return set_board_timer_alerts if surface == "board"
    return head(:unprocessable_entity) unless User::BYTE_TIMER_ALERT_SURFACES.include?(surface)

    current_user.set_byte_timer_alerts(surface, params[:on])
    current_user.save!
    render json: { surface: surface, on: current_user.byte_timer_alerts?(surface) }
  end

  # Long-lived PWAs eventually outlive the CSRF token baked into the
  # initial shell.
  def csrf
    return head :forbidden unless byte_accessible?

    render json: { token: form_authenticity_token }
  end

  # The Approve and Skip buttons on a production script's card. The card
  # repaints itself from the script once it has changed, so the answer is
  # only whether it took.
  def approve_production_script
    script = current_user.production_scripts.find(params[:id])
    ProductionScripts.approve!(script, by: current_user)
    render json: { ok: true, status: script.status }
  rescue ArgumentError => e
    render json: { ok: false, error: e.message }, status: :conflict
  end

  # Approve, Reject and Undo on a drafted Jil change's card. The card repaints
  # itself from the draft, so the answer is only whether it took.
  def decide_jil_draft
    draft = current_user.jil_drafts.find(params[:id])
    case params[:verb]
    when "approve" then JilDrafts.approve!(draft)
    when "reject"  then JilDrafts.reject!(draft)
    when "undo"    then JilDrafts.undo!(draft)
    end
    render json: { ok: true, status: draft.reload.status }
  rescue ArgumentError => e
    render json: { ok: false, error: e.message }, status: :conflict
  end

  def skip_production_script
    script = current_user.production_scripts.find(params[:id])
    ProductionScripts.skip!(script)
    render json: { ok: true, status: script.status }
  rescue ArgumentError => e
    render json: { ok: false, error: e.message }, status: :conflict
  end

  private

  # Which browser or app this is, for the settings that differ per device (the
  # text and Buddy sizes). Every browser, and the web view inside each install
  # of the app, keeps its own cookie jar, so one long-lived cookie names it.
  def byte_device
    @byte_device ||= (
      cookies.permanent[:byte_device].presence || SecureRandom.hex(8).tap { |key|
        cookies.permanent[:byte_device] = key
      }
    )
  end

  # A press on a board is its own source, so "undo" can say where it came from.
  def interaction_source
    BOARD_PRESSES.include?(action_name) ? :board : super
  end

  # A board's own timer switch (see #timer_alerts).
  def set_board_timer_alerts
    board = ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if board.nil?

    on = ActiveModel::Type::Boolean.new.cast(params[:on]).present?
    board.update!(metadata: board.metadata.to_h.merge("timer_alerts" => on))
    broadcast_convo_change(board, :updated)
    render json: { surface: :board, on: board.timer_alerts? }
  end

  # The board's own set for one thread: the TRIGGERS (routines) in its groups,
  # then the credit buttons, then the CHORES in its groups. A chore in ANY of
  # the watched groups qualifies. Serialized the same way /chores/today's chores
  # are so the circles out here read the same fields, with a `kind` tag telling
  # them apart. The action circles (routines, then credit buttons) lead — they
  # are the one-press things reached for on the way past — and the chores, which
  # carry the day's state, follow. The three sort in separate spaces (a chore's
  # `sort_order`, a routine's `position`), so there is no shared order to
  # interleave them by.
  #
  # No groups loads NOTHING rather than everything (bar its pins). A board
  # nobody has pointed at a group yet is empty and says so; filling it with
  # every chore in the house would look deliberate and be wrong.
  # The board's content is the OWNER's, shown to whoever opens it. On a board you
  # own that's just you; on a household member's shared board it's them — their
  # routines, their task buttons, the chores their board is set to show. Who's
  # looking (current_user) decides only who gets credit for a press, and that's
  # settled in the press endpoints, not here.
  def board_items_for(convo)
    return [] if convo.nil?

    # The connected list's items stand apart from the groups, after the pins.
    list_items = Buddy::BoardList.items(convo)
    tags = convo.chore_tags
    return list_items if tags.empty? && convo.pinned_chore_ids.blank?

    owner = convo.user
    day = @board_day || ChoreDay.current(owner)
    # "All" is every chore, whatever it is tagged; any other groups narrow by tag.
    wants_all = tags.any? { |t| t.casecmp?(BOARD_ALL_TAG) }
    # A board with only pins has no groups to draw chores from.
    chore_items = tags.empty? ? [] : board_chore_items(convo, owner, tags, wants_all, day)
    # The hidden filter wins over the watched groups: a chore it matches stays off.
    if convo.hidden_chore_filter.present?
      hidden_ids = Chore.board_hidden(convo.hidden_chore_filter).pluck(:id).to_set
      chore_items = chore_items.reject { |item| hidden_ids.include?(item[:id]) }
    end
    chore_items = board_hot_weighted(board_pinned_first(convo, owner, chore_items, day), day)
    pinned_items, chore_items = chore_items.partition { |item| item[:pinned] }

    # Routines and buttons come from the NAMED groups only — "All" is a chores-only
    # wildcard, so an all-chores board doesn't also sweep in every routine.
    named = tags.reject { |t| t.casecmp?(BOARD_ALL_TAG) }
    trigger_items = named.any? ? owner.buddy_routines.for_board(named).map(&:board_item) : []
    credit_items  = named.any? ? board_credit_buttons_for(owner).for_board(named).includes(:chore).map(&:board_item) : []
    # "Run this Jil task" buttons (the Whisper fed/quiet/nap/gone controls). Own
    # kind, run on a press as the task's owner — see BoardTaskButton.
    task_items = named.any? ? owner.board_task_buttons.for_board(named).includes(:task).map(&:board_item) : []

    trigger_items + credit_items + task_items + pinned_items + list_items + chore_items
  end

  BOARD_CHORE_ORDER = Arel.sql("sort_order ASC NULLS LAST, id ASC").freeze

  # The chores a board shows, serialized and ordered.
  #
  # By default a board shows its OWNER's chores: the household chores they can
  # see, their own assigned ones (the long-standing behaviour, untouched). A
  # board can instead be set to show chosen members' chores — "the general
  # household chores plus the ones assigned to Chelsea, not mine". That reaches
  # past the owner's normal visibility (a member's personal chore the owner would
  # never see on their own), so it's deliberate, set per board, and serialized AS
  # each member — the Today-visible gate keys on the assignee, so a chore has to
  # be serialized by the person it's assigned to for it to count as theirs.
  def board_chore_items(convo, owner, tags, wants_all, day)
    assignees = board_assignees(convo)
    return board_owner_chore_items(owner, tags, wants_all, day) if assignees.nil?

    base = Chore.where(chore_household_id: owner.chore_household_id).active
    base = base.tagged(tags) unless wants_all

    # General household chores (assigned to nobody) show whoever the board is
    # set to; serialize them once, as the owner.
    unassigned = base.where(assigned_to_user_id: nil).order(BOARD_CHORE_ORDER).to_a
    items = ChoreSerializerContext.for_user(owner, day: day)
      .serialize_all(unassigned).map { |c| c.merge(kind: :chore) }

    # Each chosen member's assigned chores, serialized as that member so the
    # assignee gate keeps them rather than dropping them as "someone else's".
    members = User.where(id: assignees).index_by(&:id)
    assignees.each do |mid|
      member = members[mid]
      next if member.nil?

      chores = base.where(assigned_to_user_id: mid).order(BOARD_CHORE_ORDER).to_a
      ctx = ChoreSerializerContext.for_user(member, day: day)
      items += ctx.serialize_all(chores).map { |c| c.merge(kind: :chore) }
    end

    board_chores_ordered(items)
  end

  # The default chore set: the owner's accessible chores, serialized as the owner.
  def board_owner_chore_items(owner, tags, wants_all, day)
    scope = wants_all ? owner.accessible_chores : owner.accessible_chores.tagged(tags)
    chores = scope.order(BOARD_CHORE_ORDER).to_a
    ctx = ChoreSerializerContext.for_user(owner, day: day)
    board_chores_ordered(ctx.serialize_all(chores)).map { |c| c.merge(kind: :chore) }
  end

  # Which members' assigned chores a board shows, or nil when it's never been set
  # (the default-to-owner path). An explicit empty list is a real answer — show
  # only the general household chores — so absent and empty aren't the same. Ids
  # are confined to the owner's household, so a stale or hand-written one can't
  # reach another house's chores.
  def board_assignees(convo)
    raw = convo.metadata.is_a?(Hash) ? convo.metadata["board_members"] : nil
    return nil if raw.nil?

    (Array(raw).map(&:to_i).uniq & convo.user.chore_household_user_ids)
  end

  # Chores on a board in the order Today ranks its scheduled chores: the chores
  # due today, then the carryovers. Due today ranks by priority, ties kept in
  # the Grid order (sort_order); carryovers by priority, then most recently due,
  # the ones with no derived due date last. A Dailies chore is an ordinary chore
  # here - its schedule decides whether it shows and where. Computed fresh every
  # time, so a reorder, a due date settling or a chore coming or going moves the
  # board as it moves Today.
  def board_chores_ordered(items)
    items = items.sort_by { |c| [c[:sort_order] || Float::INFINITY, c[:id]] }
    due, rest = items.partition { |c| c[:due_today] }
    sorted_due = due.sort_by.with_index { |c, i| [-board_priority_rank(c), i] }
    sorted_rest = rest.sort_by.with_index { |c, i|
      date = c[:scheduled_due_on]
      [-board_priority_rank(c), date.present? ? 0 : 1, date.present? ? -Date.iso8601(date).jd : 0, i]
    }
    sorted_due + sorted_rest
  end

  # Pinned chores lead the chores and the connected list, in their pinned order, whatever groups the
  # board watches and whether or not they're due — `pinned` is what keeps one on
  # the board when Today wouldn't show it. A pinned chore the groups also bring
  # shows once, in its pinned place.
  def board_pinned_first(convo, owner, chore_items, day)
    ids = convo.pinned_chore_ids
    return chore_items if ids.empty?

    by_id = chore_items.index_by { |item| item[:id] }
    missing = ids - by_id.keys
    if missing.any?
      found = owner.accessible_chores.active.where(id: missing).to_a
      ChoreSerializerContext.for_user(owner, day: day).serialize_all(found).each { |item|
        by_id[item[:id]] = item.merge(kind: :chore)
      }
    end
    pinned = ids.filter_map { |id| by_id[id]&.merge(pinned: true) }
    pinned + chore_items.reject { |item| ids.include?(item[:id]) }
  end

  # A hot chore carries the weight the morning hot-pick draw gives it, so the
  # board can draw among them the same way for its pet's dreams (see
  # Buddy::BoardDream).
  def board_hot_weighted(items, day)
    hot_ids = items.filter_map { |item| item[:id] if item[:hot_multiplier].present? }
    return items if hot_ids.empty?

    weights = ChoreDailyResetWorker.new.selection_weights(Chore.where(id: hot_ids).to_a, day)
    items.map { |item| weights.key?(item[:id]) ? item.merge(hot_weight: weights[item[:id]]) : item }
  end

  # none → 0 … critical → 4, the same ladder the Today page ranks priority by.
  # Unknown or missing reads as normal, matching the client's default.
  def board_priority_rank(item)
    %w[none low normal high critical].index(item[:priority].to_s) || 2
  end

  # The groups a board can watch: chore and credit-button tags are household-wide,
  # routine tags and broadcast groups are the viewer's own, unioned and de-duped
  # case-insensitively so "Work" is offered once however it was typed.
  def board_tag_names
    names = (current_user.accessible_chores.tag_names +
      current_user.buddy_routines.tag_names +
      board_credit_buttons.tag_names +
      Buddy::BoardFeedGroups.names(current_user)).uniq(&:downcase).sort_by(&:downcase)
    # "All" leads, and drops any real tag that happens to collide with it.
    [BOARD_ALL_TAG] + names.reject { |n| n.casecmp?(BOARD_ALL_TAG) }
  end

  # Credit buttons the viewer can see — their whole household's, since a shared
  # board shows the same buttons to everyone in the house. Empty when the viewer
  # has no household rather than raising, so a board still loads.
  def board_credit_buttons
    board_credit_buttons_for(current_user)
  end

  # Credit buttons belong to a household, not a person, so a board shows the same
  # ones to everyone in the house. Scoped by the board OWNER's household when
  # building a board's items (a shared board is the owner's), by the viewer's
  # when managing buttons — the same household in both cases, since a board is
  # only ever shared within one.
  def board_credit_buttons_for(user)
    return ChoreCreditButton.none if user.chore_household_id.nil?

    ChoreCreditButton.where(chore_household_id: user.chore_household_id)
  end

  # When a board press happened, as the board says: never in the future, and
  # the server's clock when it didn't say.
  def board_press_time(raw)
    return Time.current if raw.blank?

    at = Time.iso8601(raw.to_s)
    [at, Time.current].min
  rescue ArgumentError
    Time.current
  end

  # Task buttons a press may run: your own, plus a household member's, so a
  # shared board's buttons work. The run is still as the task's owner; the
  # board's own view gate is what keeps a stranger from ever reaching here.
  def board_task_buttons_scope
    return current_user.board_task_buttons if current_user.chore_household_id.nil?

    BoardTaskButton.where(user_id: current_user.chore_household_user_ids)
  end

  def credit_button_params
    permitted = params.require(:button).permit(
      :label, :color, :chore_id, :credit_user_id, tags: []
    )
    if (csv = params.dig(:button, :tags_csv))
      permitted[:tags] = csv.to_s.split(",").map(&:strip).compact_blank
    end
    permitted
  end

  # The chores a board's pickers search (a button's chore, a pin): every active
  # chore this person can see, with what the shared chore search matches on
  # (name, short name, aliases) and the icon each is recognized by.
  def household_chore_options
    chores = current_user.accessible_chores.active.order(Arel.sql("LOWER(name) ASC")).to_a
    ctx = ChoreSerializerContext.for_user(current_user, day: ChoreDay.current(current_user))
    chores.map { |chore|
      {
        id:         chore.id,
        name:       chore.name,
        short_name: chore.short_name.presence || chore.name,
        aliases:    Array(chore.aliases),
      }.merge(ChoreSerializer.new(chore, viewer: current_user, ctx: ctx).icon_fields)
    }
  end

  # Who a button can credit: the members of this person's household.
  # The board's doer setting as its select spells it.
  def board_doer_value(convo)
    return "ask" if convo.asks_who?

    convo.doer&.id.to_s
  end

  def household_member_options
    return [] if current_user.chore_household_id.nil?

    User.where(chore_household_id: current_user.chore_household_id)
      .order(Arel.sql("LOWER(username) ASC"))
      .pluck(:id, :username)
      .map { |id, name| { id: id, name: name } }
  end

  # Answers with the button as its list row AND as the circle the board draws,
  # so the board can put it in place without fetching itself again.
  def save_task_button(button, status: :ok)
    attrs = params.require(:button).permit(:label, :icon, :color, :task_id)
    task = current_user.accessible_tasks.find_by(id: attrs[:task_id]) if attrs.key?(:task_id)
    return render(json: { errors: ["Pick a task"] }, status: :unprocessable_entity) if attrs.key?(:task_id) && task.nil?

    button.assign_attributes(attrs.except(:task_id))
    button.task = task if task
    button.tags = params[:button][:tags_csv].to_s.split(",").map(&:strip).compact_blank if params[:button].key?(:tags_csv)

    if button.save
      announce_board_change
      render json: { button: task_button_wire(button), item: button.board_item }, status: status
    else
      render json: { errors: button.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # Other screens showing the board it was changed from fetch it again.
  # The board a list press came from and the item, when it's on the list that
  # board shows.
  def board_list_item
    convo = ByteConversation.accessible_boards_for(current_user).find_by(id: params[:conversation_id])
    list = convo && Buddy::BoardList.list_for(convo)
    return [convo, nil] if list.nil?

    [convo, list.list_items.with_deleted.where(permanent: false).find_by(id: params[:id])]
  end

  # When a press made offline happened: the time it carries, if it's a sane one.
  def board_pressed_at(value)
    at = Time.zone.parse(value.to_s) if value.present?
    at && at <= Time.current && at > 1.day.ago ? at : Time.current
  rescue ArgumentError
    Time.current
  end

  def announce_board_change
    board = current_user.byte_conversations.active.buddy.board.find_by(id: params[:conversation_id])
    broadcast_convo_change(board, :updated) if board
  end

  def task_button_wire(button)
    {
      id:        button.id,
      label:     button.label,
      icon:      button.icon,
      color:     button.color,
      tags:      button.tags,
      task_id:   button.task_id,
      task_name: button.task&.name,
      monitor:   button.monitor_channel,
    }
  end

  def credit_button_wire(button)
    {
      id:               button.id,
      label:            button.label,
      color:            button.color,
      tags:             button.tags,
      chore_id:         button.chore_id,
      chore_name:       button.chore&.name,
      credit_user_id:   button.credit_user_id,
      credit_user_name: button.credit_user&.username,
    }
  end

  # Which thread the page opens on, and the list beside it. `only_buddy`
  # narrows the whole page to Buddy threads; a non-owner is already pinned
  # there, and the kiosk pins itself there too.

  def load_thread(only_buddy: false, prefer: nil)
    buddy = only_buddy || buddy_only?
    # Boards are their own surface (/board), never a chat-drawer row — the
    # board action loads its thread directly rather than through here.
    scope = current_user.byte_conversations.active.not_board.ordered
    scope = scope.buddy if buddy
    @conversations = scope.to_a
    @conversation  = open_thread(prefer) || default_conversation(buddy)
    @messages      = @conversation.visible_messages.chronological.last(HISTORY_LIMIT)
  end

  # Which of the visible threads to open, most specific first: one the URL
  # named, then one this page was set to (the kiosk's pin), then whichever
  # spoke most recently.
  #
  # Resolved against @conversations throughout, so an archived thread, someone
  # else's, or a claude thread a buddy-only member asked for all fall through
  # rather than being honoured.
  def open_thread(preferred_id)
    requested_conversation ||
      @conversations.detect { |c| c.id == preferred_id } ||
      @conversations.first
  end

  def authorize_owner
    return if byte_accessible?
    return if redirect_to_about_page

    head :forbidden
  end

  # See User#byte_access?, which the hero's own controllers share.
  def byte_accessible?
    current_user&.byte_access?
  end

  # Non-owner household members get Buddy ONLY. claude/bash/jarvis modes
  # hand off to the owner's Mac, so they stay owner-exclusive; everyone
  # else is pinned to :buddy for both new conversations and dispatch.
  def buddy_only?
    !current_user&.me?
  end

  # Where a new thread should open. Only meaningful for the modes that have a
  # working directory at all — a Buddy thread has no shell and no filesystem, so
  # a cwd on one would be a value nothing reads.
  #
  # Rails is the source of truth only until the Mac has state of its own: the
  # Mac seeds from this on the first turn and owns it from then on, because
  # `!cd` has to keep working and a stale value here must never yank a session
  # out from under someone mid-conversation.
  CWD_MODES = %w[claude bash].freeze

  def starting_cwd(mode)
    return {} unless CWD_MODES.include?(mode.to_s)

    path = params[:cwd].to_s.strip
    return {} if path.empty? || !ByteWorkspaces.plausible?(path)

    { "cwd" => ByteWorkspaces.tidy(path) }
  end

  # `{id} [{body}] {description}`, per the shape asked for.
  #
  # The id leads for a reason beyond reading order: ListItem.add pulls a
  # LEADING `[Section]` off an item name and files the row under that section,
  # dropping the bracketed text from what you see. A line starting with the
  # quoted body would lose the body. Newlines are flattened for the same class
  # of reason — a list item is one line, and a pasted multi-line reply would
  # otherwise arrive as one long unreadable run.
  def report_line(message)
    body = message.body.to_s.squish.truncate(REPORT_BODY_CAP)
    note = params[:description].to_s.squish
    ["##{message.id}", "[#{body}]", note.presence].compact.join(" ")
  end

  # First-open conversation, for when there's nothing to open. Owners get the
  # normal claude default; buddy-only members and the kiosk get a Buddy thread,
  # since neither has any use for another kind.
  def default_conversation(only_buddy=buddy_only?)
    # Landing with nothing to open IS starting a new thread, and for somebody
    # who only has Buddy it is their first one - the place an introduction is
    # worth the most.
    if only_buddy
      convo = current_user.byte_conversations.create!(mode: :buddy)
      Buddy::Intro.start!(convo)
      return convo
    end

    ByteConversation.default_for(current_user)
  end

  # The thread the URL asks for. The client keeps the open one in the query
  # string (see `rememberConversationInUrl`) so a reload comes back to what you
  # were reading. Without it #show falls back to "whichever thread has the
  # newest message" — a different thread any time a watch fired somewhere else
  # while you were away, which then rendered the page in THAT pet's name,
  # avatar and favicon over the thread the client restored.
  #
  # Resolved against the visible list rather than by id, so an archived thread,
  # someone else's, or a claude thread a buddy-only member asked for all fall
  # straight back to the default instead of being honoured.
  def requested_conversation
    id = params[:conversation_id].presence
    return nil if id.blank?

    @conversations.detect { |c| c.id == id.to_i }
  end

  # Resolve the target conversation for this request. Falls back to the
  # user's default (creating one if absent) when no id is passed — that
  # keeps legacy clients working while migration is in flight.
  def resolve_conversation(missing_ok: false)
    id = params[:conversation_id].presence
    if id.present?
      convo = current_user.byte_conversations.find_by(id: id)
      return nil if convo.nil? && missing_ok
      return convo if convo
    end

    ByteConversation.default_for(current_user)
  end

  def normalized_mode(raw)
    sym = raw.to_s.downcase.to_sym
    ByteConversation.modes.key?(sym.to_s) ? sym : :claude
  end

  # Which companion a new Buddy thread wears. Empty when they didn't pick one
  # or it isn't a Buddy thread, which leaves ByteConversation's before_create
  # to seed the account's own default exactly as it always did. An unknown
  # theme is dropped for the same reason: falling back to their default beats
  # storing a string nothing in Buddy::Themes can render.
  def requested_theme(mode)
    return {} unless mode.to_sym == :buddy

    theme = params[:buddy_theme].to_s.downcase.to_sym
    return {} unless Buddy::Themes.keys.include?(theme)

    { buddy_theme: theme, theme_chosen: true }
  end

  def blob_wire(blob)
    {
      signed_id:    blob.signed_id,
      filename:     blob.filename.to_s,
      content_type: blob.content_type,
      byte_size:    blob.byte_size,
      url:          Rails.application.routes.url_helpers.rails_blob_path(blob),
    }
  end

  # Client sends `client_ts` as JS `Date.now()` — a millisecond epoch.
  def client_ts_from(raw)
    ts = raw.to_i
    return nil if ts <= 0

    seconds = ts / 1000.0
    parsed = Time.zone.at(seconds) rescue nil
    return nil if parsed.nil?
    return nil if parsed < 1.day.ago || parsed > 1.day.from_now

    parsed
  end

  def broadcast(message)
    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message, message: message.as_wire },
    })
  end

  def broadcast_convo_change(convo, kind)
    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :conversation, event: kind, conversation: convo.as_wire },
    })
  end

  # A read goes out as its own kind rather than through broadcast_convo_change.
  # The conversation record hasn't changed — nothing about the row wants
  # repainting — and the only thing the other devices have to do is drop a
  # count they're holding. Sending the whole wire object would invite a client
  # that is LOOKING at this thread to redraw its header for someone else's tap.
  def broadcast_convo_read(convo)
    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    {
        kind:            :conversation_read,
        conversation_id: convo.id,
        unread_total:    ByteConversation.unread_total_for(current_user),
      },
    })
  end

  # `/cd <path>` — move a thread's working directory.
  #
  # Distinct from the Mac's `!cd`, which changes the shell's cwd as a side
  # effect of running a command. This is the deliberate version: it writes the
  # conversation record and pushes to the Mac, so it works on a thread that has
  # never run anything, and it survives the Mac being asleep (the Mac reads the
  # record when it next wakes).
  def handle_cd(conversation, arg)
    return "usage: `/cd ~/code/some-project` — currently #{current_cwd(conversation)}" if arg.empty?
    return "`#{arg}` doesn't look like a directory." unless ByteWorkspaces.plausible?(arg)

    path = ByteWorkspaces.tidy(arg)
    conversation.update!(metadata: conversation.metadata.to_h.merge("cwd" => path))
    broadcast_convo_change(conversation, :updated)

    reached = ByteLocal.set_cwd(
      conversation_id: conversation.id,
      cwd:             path,
      machine:         conversation.machine,
    )
    known   = ByteWorkspaces.all(conversation.machine).include?(path)
    machine = ByteLocal.name_of(conversation.machine)
    [
      "Working directory set to `#{path}`.",
      ("#{machine.upcase_first} didn't answer, so this takes effect when it next wakes." unless reached),
      ("Note: that isn't one of the directories #{machine} has reported." unless known),
    ].compact.join(" ")
  end

  # `/machine laptop` - run this thread's turns on the other Mac. A mode change
  # already picks the usual one; this is for the exception, like a Claude
  # thread adopting a session that was started in a terminal on the laptop.
  #
  # The Claude session id is kept in each Mac's own state file, so the move
  # starts a fresh session on the new machine rather than carrying one over.
  def move_machine(conversation, arg)
    current = conversation.machine.to_sym
    usage   = "usage: `/machine mini|laptop` - this thread runs on #{ByteLocal.name_of(current)}."
    return usage if arg.empty?

    target = arg.downcase.to_sym
    return usage unless ByteConversation.machines.key?(target.to_s)
    return "Already on #{ByteLocal.name_of(target)}." if target == current
    return "#{conversation.mode.capitalize} threads don't run on a Mac." unless conversation.mac?

    ByteLocal.reset_claude_session(conversation_id: conversation.id, machine: target)
    metadata = conversation.metadata.to_h.merge("claude_session_id" => nil, "claude_session_name" => nil)
    conversation.update!(machine: target, metadata: metadata)
    broadcast_convo_change(conversation, :updated)
    "Moved to #{ByteLocal.name_of(target)}. The next turn starts a fresh Claude session there."
  end

  def machine_note(conversation)
    return "" unless conversation.mac? && conversation.saved_change_to_machine?

    " It runs on #{ByteLocal.name_of(conversation.machine)}."
  end

  # The message they long-pressed to reply to, by id. The client sends it on its
  # own or inside `metadata`, as a descriptor of which only the id is taken.
  def reply_to_param(incoming_meta=nil)
    incoming_meta ||= ((params[:metadata] || {}).to_unsafe_h rescue {})
    reply_to = params[:reply_to].presence || incoming_meta.to_h.symbolize_keys[:reply_to]
    reply_to.is_a?(Hash) ? reply_to["id"] : reply_to
  end

  def current_cwd(conversation)
    "`#{conversation.metadata.to_h["cwd"].presence || ByteWorkspaces::DEFAULT}`"
  end

  # Slash commands whose scope is the Byte conversation record itself.
  # Returns a persisted acknowledgement message (system kind, inbound) or
  # nil if the command isn't ours to handle — caller falls through to the
  # normal Mac pipeline.
  def handle_rails_slash_command(conversation, body, attachment_signed_ids: [])
    verb, arg = body[1..].to_s.strip.split(/\s+/, 2)
    verb = verb.to_s.downcase
    arg  = arg.to_s.strip

    case verb
    when "rename"
      return ack(conversation, "usage: `/rename NEW NAME`") if arg.empty?

      old_name = conversation.display_name
      conversation.update!(name: arg)
      broadcast_convo_change(conversation, :updated)
      ack(conversation, "Renamed **#{old_name}** → **#{arg}**")
    when "archive"
      conversation.update!(archived: true)
      broadcast_convo_change(conversation, :archived)
      ack(conversation, "Archived **#{conversation.display_name}**")
    when "cd"
      return ack(conversation, "Buddy threads have no working directory.") if buddy_only?

      return ack(conversation, handle_cd(conversation, arg))
    when "mode"
      return ack(conversation, "Buddy is the only mode available to you.") if buddy_only?

      new_mode = normalized_mode(arg)
      return ack(conversation, "usage: `/mode claude|bash|jarvis|buddy`") if arg.empty?

      conversation.update!(mode: new_mode)
      broadcast_convo_change(conversation, :updated)
      ack(conversation, "Mode set to **#{new_mode}** for this conversation.#{machine_note(conversation)}")
    when "machine"
      return ack(conversation, "Buddy threads don't run on a Mac.") if buddy_only?

      ack(conversation, move_machine(conversation, arg))
    when "j", "jarvis"
      # Not ours to answer: ByteMessageIntake routes the words to Jarvis, the
      # same way it does for the Mac CLI, which never comes through here. Only
      # the empty one stops, because there is nothing to say.
      return ack(conversation, "Jarvis is the owner's.") if buddy_only?
      return ack(conversation, "usage: `/j COMMAND`") if arg.empty?

      nil
    when "feature"
      # Claude on the Mini builds it and opens a PR (FeatureBuilder). It runs
      # in the owner's checkout, so it's the owner's.
      return ack(conversation, "Feature builds are the owner's.") if buddy_only?

      FeatureBuilder.start!(
        user:                  current_user,
        conversation:          conversation,
        text:                  arg,
        typed:                 body,
        local_id:              params[:local_id].to_s.presence,
        attachment_signed_ids: attachment_signed_ids,
      )
    when "audit"
      # A Feature Builder that reads the recent traffic and fixes what it
      # finds (FeatureBuilder::Audit), with what to look at as the argument.
      return ack(conversation, "Audits are the owner's.") if buddy_only?

      FeatureBuilder::Audit.start!(
        user:                  current_user,
        conversation:          conversation,
        note:                  arg,
        typed:                 body,
        local_id:              params[:local_id].to_s.presence,
        attachment_signed_ids: attachment_signed_ids,
      )
    when "q"
      # A read-only Claude on the Mini that answers or writes a production
      # script, and hands code on as a `/feature` (FeatureBuilder::Quick).
      return ack(conversation, "Quick sessions are the owner's.") if buddy_only?

      FeatureBuilder::Quick.start!(
        user:                  current_user,
        conversation:          conversation,
        text:                  arg,
        typed:                 body,
        local_id:              params[:local_id].to_s.presence,
        reply_to_id:           reply_to_param,
        attachment_signed_ids: attachment_signed_ids,
      )
    when "today"
      send_today_briefing(conversation)
    when "listen"
      # Listening to a call on the Mac by hand (Buddy::CallAsk): the question
      # itself when no style is given, else a line saying what's starting.
      kind, said = Buddy::CallAsk.slash!(user: current_user, conversation: conversation, arg: arg)
      kind == :message ? said : ack(conversation, said)
    when "buddy"
      switch_buddy_theme(conversation, arg)
    when "compact", "forget", "reset"
      compact_conversation(conversation)
    when "fork", "continue"
      # Spin up a brand-new conversation with the same mode + same cwd.
      # Useful when the old shell died and left corrupt state, or the
      # Claude session hit a dead end and the user wants a clean slate
      # in the same directory.
      fork_conversation(conversation, arg.presence)
    end
  end

  # `/today` — the briefing, on demand.
  #
  # The scheduled one is a recurring reminder (Buddy::TodaySchedule) and the
  # hero chip that used to run one by hand is long gone, which left asking for
  # a briefing dependent on the model choosing to reach for the `today_briefing`
  # tool — and that tool's own description tells it that almost nothing said to
  # it is a reason to. A typed command is the deterministic way back in.
  #
  # `scheduled: false` skips the sleep guard on purpose, matching the comment on
  # Buddy::TodayBriefing.deliver!: somebody typing this at 2am has already
  # answered the question the guard exists to ask.
  #
  # Returns the SEED, not an acknowledgement, and that is the whole trick.
  #
  # Every other slash command acks because it has something to report. This one
  # doesn't: the briefing is the answer, and it opens with a greeting its prompt
  # works harder on than anything else. A line above saying it's on its way is
  # the receipt the `today_briefing` tool already refuses for the same reason —
  # "a 'Called Today ✓' pill over a message that opens with a greeting is the
  # chip saying what the next line is about to say".
  #
  # The seed is a real persisted message, so the caller has something to render,
  # and it carries `hidden: true`, which the client drops on sight (see
  # byte/index.js). So nothing appears until the briefing itself does.
  def send_today_briefing(conversation)
    unless conversation.buddy?
      return ack(conversation, "`/today` is a Buddy thing - this conversation is in #{conversation.mode} mode.")
    end

    Buddy::TodayBriefing.deliver!(conversation.user, conversation, scheduled: false)
  end

  # Swap which pet this Buddy thread wears, mid-conversation. The theme lives on
  # the row, so the next turn's persona, voice profile, and face vocabulary all
  # follow automatically. The stored expression is reset to `neutral` because a
  # mood from the old pet (e.g. Moss's `wink`) has no art in the new one and
  # would render blank.
  def switch_buddy_theme(conversation, arg)
    return ack(conversation, "`/buddy` is a Buddy thing - this conversation is in #{conversation.mode} mode.") unless conversation.buddy?

    theme  = arg.downcase
    themes = Buddy::Themes.keys.map(&:to_s)
    return ack(conversation, "usage: `/buddy #{themes.join("|")}`") unless themes.include?(theme)

    name = Buddy::Themes.name_for(theme)
    return ack(conversation, "This thread is already **#{name}**!") if conversation.buddy_theme.to_s == theme

    conversation.update!(buddy_theme: theme, buddy_expression: "neutral")
    broadcast_convo_change(conversation, :updated)
    ack(conversation, "This thread is **#{name}** now. Say hi!")
  end

  # Drop a RESET POINT in the thread: everything above it stops being sent as
  # history, and everything from here on is the whole conversation as far as the
  # model is concerned. `/compact`, `/forget`, and `/reset` are the same thing.
  #
  # `buddy_recap_at` is the line Buddy::GPT::History truncates at, so moving it
  # to now means the next turn opens on an empty transcript. Nothing is deleted:
  # the messages stay on screen and scrollable, and memories, this thread's
  # notes, stashed ideas, chores, reminders, and watches are all separate records
  # that never went through history in the first place. It's a fresh start
  # without losing the thread you were in.
  #
  # Distinct from Buddy::Compactor, which summarizes the stretch first and hands
  # the recap forward. This is the version you reach for when the history itself
  # is the problem — Buddy answering from the shape of the last few turns rather
  # than from the request in front of it — so the recap is cleared, not written.
  def compact_conversation(conversation)
    return ack(conversation, "`/reset` is a Buddy thing - this conversation is in #{conversation.mode} mode.") unless conversation.buddy?

    # The day lines are the app's, not turns.
    history = Buddy::GPT::History.build(conversation, upto: nil)
    dropped = history.count { |item| item[:role] != :developer }
    metadata = (conversation.metadata || {}).merge(
      "buddy_recap"    => nil,
      "buddy_recap_at" => Time.current.iso8601(6),
    ).compact
    conversation.update!(metadata: metadata)
    # The topic line goes with it. This command exists for "Buddy answering from
    # the shape of the last few turns rather than from the request in front of
    # it", and the topic is that shape in one sentence, sitting in the prompt
    # under a heading that says it is what's happening right now. Clearing the
    # history and leaving it behind removes the transcript and keeps the
    # summary of it, which is the half that was doing the steering.
    Buddy::TopicState.clear!(conversation)

    # Worded as the APP reporting, not the companion talking. A slash ack is a
    # `kind: :system` message that happens to sit in the same bubble the pet
    # uses, and "Fresh start from here" read as Byte's voice in a Suki thread —
    # which is nobody's, since Suki didn't say it and Byte isn't in the room.
    # Naming the companion instead of speaking as one settles whose history it
    # is without putting words in anybody's mouth.
    ack(
      conversation,
      "History cleared. The last #{dropped} #{"turn".pluralize(dropped)} won't be sent to " \
      "**#{conversation.buddy_name}** any more — everything above is still on screen, and " \
      "memories, notes, reminders, and watches are untouched.",
    )
  end

  def fork_conversation(source, custom_name)
    cwd = source.metadata.is_a?(Hash) ? source.metadata["cwd"] : nil
    new_name = custom_name.presence || "#{source.display_name} (continued)"

    forked = current_user.byte_conversations.create!(
      name:            new_name,
      mode:            source.mode,
      metadata:        cwd ? { cwd: cwd, forked_from: source.id } : { forked_from: source.id },
      last_message_at: Time.current,
    )
    broadcast_convo_change(forked, :created)

    body = "Forked → **#{forked.display_name}** (mode: #{forked.mode}#{", cwd: #{cwd}" if cwd})"
    ack(source, body)
  end

  # Persist + broadcast a system-kind acknowledgement bubble that stays
  # in the same conversation. Used for every Rails-owned slash reply.
  def ack(conversation, body)
    message = conversation.byte_messages.create!(
      user:         current_user,
      direction:    :inbound,
      state:        :delivered,
      body:         body,
      metadata:     { kind: :system, source: :slash },
      delivered_at: Time.current,
    )
    broadcast(message)
    message
  end
end
