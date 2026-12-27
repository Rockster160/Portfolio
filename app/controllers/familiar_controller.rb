class FamiliarController < ApplicationController
  HEARTH_PRESSES = %w[
    press_hearth_button
    press_hearth_spell
    check_hearth_list_item
    uncheck_hearth_list_item
  ].freeze

  before_action :authorize_user, except: [:csrf, :manifest, :hearth_manifest]
  before_action :authorize_owner, except: [:csrf, :manifest, :hearth_manifest]
  helper_method :familiar_device

  MONITOR_CHANNEL = :familiar
  # Page size for both the initial render and paginated back-scroll.
  # Matches the client's localStorage cap so a cold-open fetch fills it
  # exactly. `?limit=` can override up to MAX_LIMIT for larger bootstraps.
  HISTORY_LIMIT = 50
  MAX_LIMIT     = 200

  HEARTH_ALL_TAG = Conversation::HEARTH_ALL_TAG

  def show
    load_thread
  end

  # The wall-tablet view: the pet at full size with the rituals pinned to the
  # Quick grid as buttons underneath, and none of the chrome. Same page, same
  # socket, same everything — `@kiosk` only decides what's on screen, so a
  # ritual tapped here goes through the identical path a tap in the popover
  # does.
  #
  # Familiar-only, since there is no keyboard here and a claude/bash thread is
  # nothing BUT typing. Which Familiar is whichever one the pinned thread wears —
  # set it from the screen itself, and the character, name, palette and persona
  # all move together.
  def kiosk
    @kiosk = true
    load_thread(only_familiar: true, prefer: current_user.conversations.kiosk.pick(:id))
    @rituals = current_user.rituals.for_kiosk.to_a
    render :show
  end

  # The chore hearth: the kiosk's surface with one group of chores on it as big
  # circles, instead of the ritual pad.
  #
  # /hearth — the index of the hearths you have: a card per hearth (its pet + name)
  # with the groups it watches below, each opening its wall. A hearth is its own
  # kind of thread (metadata "hearth"), so it stays out of the chat drawer and
  # off the path anything self-initiated takes.
  def hearth_index
    @hearths = Conversation.accessible_hearths_for(current_user).ordered.to_a
    render :hearth_index
  end

  # POST /hearth — make a new hearth and open it. Flagged from birth, so it is
  # never a chat-drawer row; its groups are chosen on the hearth itself.
  def create_hearth
    convo = current_user.conversations.create!(
      mode:            :familiar,
      name:            params[:name].to_s.strip.presence,
      last_message_at: Time.current,
      metadata:        { "hearth" => true },
    )
    redirect_to familiar_hearth_thread_path(convo)
  end

  # GET /hearth/:id — one hearth's wall: the kiosk's chrome-less surface with a pad
  # of chore/ritual/credit circles instead of the ritual pad. `@hearth` decides
  # what sits below the pet. Which chores is the THREAD's business (its
  # chore_tags), so the same hearth opens the same on a phone and on the wall.
  # Loaded directly rather than through load_thread, because a hearth is kept out
  # of that list. Familiar-only, like the kiosk — there is no composer.
  def hearth
    convo = Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    return redirect_to familiar_hearth_path if convo.nil?

    @kiosk = true
    @hearth = true
    @conversation  = convo
    @conversations = [convo]
    @messages      = convo.visible_messages.chronological.last(HISTORY_LIMIT)
    @hearth_tags = convo.chore_tags
    @hearth_day = ChoreDay.current(convo.user)
    @hearth_items_json = hearth_items_for(convo)
    # The face it opens on, including a hot chore it is dreaming of this half
    # hour: the script makes the same draw, so nothing flips once it runs.
    chore_dream = convo.chore_dreams? && Familiar::HearthDream.pick(
      @hearth_items_json,
      convo.id,
      pace:         convo.dream_pace,
      utc_offset:   Time.current.in_time_zone(convo.user.timezone).utc_offset / 60,
      dismissed_at: convo.dream_dismissed_at,
    ).present?
    @hearth_held_face = Familiar::HearthFace.showing(convo, chore_dream:)
    # Only the owner configures a hearth, so the settings the picker offers are
    # theirs alone; a member looking at a shared hearth gets the pad, not the
    # knobs. hearth_assignees is nil until it's been set, which the picker shows
    # as "just me".
    @hearth_owned = convo.user_id == current_user.id
    if @hearth_owned
      @hearth_doer = hearth_doer_value(convo)
      @hearth_members_options = household_member_options
      @hearth_member_ids = hearth_assignees(convo) || [convo.user_id]
      @hearth_list_options = convo.user.lists.order(:name).pluck(:id, :name)
    end
    render :show
  end

  # GET /:theme.webmanifest and /:theme_kiosk.webmanifest — a pet's install
  # manifests, built from its companion class. Served without a session for
  # the same reason as #hearth_manifest: a browser fetches a manifest with no
  # cookies. Nothing in one is private.
  def manifest
    theme = params[:manifest].delete_suffix("_kiosk")
    return head(:not_found) unless Familiar::Companion.all.key?(theme.to_sym)

    render json: Familiar::Manifest.for(theme, kiosk: params[:manifest].end_with?("_kiosk")),
      content_type: "application/manifest+json"
  end

  # GET /hearth/:conversation_id/manifest.webmanifest — a hearth's OWN install
  # manifest. Added to a home screen, a hearth has to come back to THAT hearth
  # wearing THAT hearth's pet — the shared per-theme kiosk manifest it used to
  # borrow opened the ritual pad (/kiosk) and installed every hearth under one
  # icon. Generated from the hearth's live familiar_theme, so re-theming the hearth
  # re-skins the installed icon the next time it is added. Mirrors
  # TimersController#page_manifest.
  #
  # Served without a session: a browser fetches a manifest with no cookies, so
  # behind the login it was a redirect to /login, and iOS, finding no manifest,
  # saved a bookmark instead of an app. The page links it with a signed `key`,
  # which is what stands in for the session - an id alone opens nothing.
  def hearth_manifest
    convo = Conversation.find_signed(params[:key].to_s, purpose: :hearth_manifest)
    return head(:not_found) if convo.nil? || convo.id != params[:conversation_id].to_i || !convo.hearth?

    theme = convo.familiar_theme.to_s
    chrome = Familiar::Themes.for(theme)
    # Installed under the pet it wears, the way every Familiar app is; the hearth's
    # own name stays the tab title and the description.
    label = convo.familiar_name
    path = familiar_hearth_thread_path(convo)

    render json: {
      short_name:       label.truncate(12),
      name:             label,
      icons:            [
        { src: "/#{theme}_favicon/web-app-manifest-192x192.png", sizes: "192x192", type: "image/png", purpose: "maskable" },
        { src: "/#{theme}_favicon/web-app-manifest-512x512.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
      ],
      id:               "familiar-hearth-#{convo.id}",
      start_url:        "#{path}?source=pwa",
      scope:            "/",
      background_color: chrome[:color],
      display:          :standalone,
      orientation:      :any,
      theme_color:      chrome[:color],
      description:      "Hearth: #{convo.display_name}",
    }, content_type: "application/manifest+json"
  end

  # GET /familiar/hearth/items — the hearth's live set for a thread: the chores of its
  # group AND the rituals of its group, merged and ordered. The
  # client's resync hits this rather than /chores/sync, because /chores/sync
  # knows nothing about rituals and would drop them from the hearth every time.
  def hearth_items
    convo = Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    @hearth_day = ChoreDay.current(convo.user)
    render json: { items: hearth_items_for(convo) }
  end

  # GET /familiar/version — the shell version a fresh page would carry. A wall
  # screen asks after its socket comes back (a deploy restarts the server) and
  # reloads itself when its own page is older.
  def version
    render json: { version: ShellVersion.current }
  end

  # GET /familiar/hearth/tags — every group a hearth can be pointed at. The union of
  # the household's chore tags, the viewer's ritual tags and the groups their
  # broadcasts are aimed at, so a group that holds only rituals or only a feed
  # is offered just the same as one that holds only chores.
  def hearth_tags
    render json: { tags: hearth_tag_names }
  end

  # GET /familiar/hearth/buttons?tag= — the credit buttons for a group, plus the
  # options the settings form needs (household chores and members). Household
  # scope: a shared hearth's buttons belong to the house, not to one person.
  def hearth_buttons
    tags = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    buttons = tags.any? ? hearth_credit_buttons.for_hearth(tags) : hearth_credit_buttons.none

    render json: {
      buttons: buttons.map { |b| credit_button_wire(b) },
      chores:  household_chore_options,
      members: household_member_options,
      # A new button credits YOU by default - the common case is marking your own
      # work, and crediting someone else is the deliberate exception.
      me:      current_user.id,
    }
  end

  # POST /familiar/hearth/buttons — make a credit button.
  def create_hearth_button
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

  # PATCH /familiar/hearth/buttons/:id
  def update_hearth_button
    button = hearth_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.assign_attributes(credit_button_params)

    if button.save
      render json: credit_button_wire(button)
    else
      render json: { errors: button.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # DELETE /familiar/hearth/buttons/:id
  def delete_hearth_button
    button = hearth_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.destroy!
    head :no_content
  end

  # POST /familiar/hearth/buttons/:id/press — the press. Marks the button's chore done
  # and CREDITS its chosen member (pebbles, streak and that person's automations
  # land on them), recorded_by whoever actually tapped. Answers with the fresh
  # chore so a hearth can update that chore's own circle if it's also on screen.
  #
  # Deliberately touches nothing about the thread it came from — no pin, no
  # primary, no theme — so pressing a button on one Familiar's hearth never disturbs
  # which Familiar is anyone's main one.
  def press_hearth_button
    button = hearth_credit_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    chore = button.chore
    return head(:unprocessable_entity) if chore.nil? || chore.archived?

    Interaction.current&.describe(chore.name)

    # A button for whoever did it asks the hearth's owner, the way a chore pressed
    # on that hearth does; on a hearth set to the person who uses it, it credits
    # them; anywhere else it credits whoever pressed it.
    #
    # A hearth sends its presses from a queue, so one made offline arrives late
    # carrying when it happened, and one whose answer was lost arrives twice
    # with the same mutation id - credited once, at the time it was pressed.
    at = hearth_press_time(params[:client_completed_at])
    mutation_id = params[:client_mutation_id].presence
    repeat = mutation_id && ChoreCompletion.exists?(client_mutation_id: mutation_id)
    credited = button.credit_user
    hearth = Conversation.asking_hearth_for(current_user, params[:hearth_id]) if credited.nil? && !repeat
    asked = hearth && ChoreWhoDidIt.ask!(hearth.user, chore, at: at)
    unless asked || repeat
      credited ||= Conversation.accessible_hearths_for(current_user).find_by(id: params[:hearth_id])&.doer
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

  # GET /familiar/hearth/spell_buttons?tags= — the hearth owner's spell buttons for its
  # groups, and the spells one can be pointed at (searched in the picker). A
  # sigil wants arguments a press can't give, so it isn't offered.
  def hearth_spell_buttons
    tags = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    buttons = tags.any? ? current_user.hearth_spell_buttons.for_hearth(tags).includes(:spell) : []
    spells = current_user.accessible_spells.active.to_a.reject(&:sigil?).sort_by { |spell|
      spell.name.to_s.downcase
    }

    render json: {
      buttons: buttons.map { |b| spell_button_wire(b) },
      spells:  spells.map { |spell| { id: spell.id, name: spell.name, monitor: spell.monitor } },
    }
  end

  # POST /familiar/hearth/spell_buttons — a button that casts a spell.
  def create_hearth_spell_button
    button = current_user.hearth_spell_buttons.new
    save_spell_button(button, status: :created)
  end

  # PATCH /familiar/hearth/spell_buttons/:id
  def update_hearth_spell_button
    button = current_user.hearth_spell_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    save_spell_button(button)
  end

  # DELETE /familiar/hearth/spell_buttons/:id
  def delete_hearth_spell_button
    button = current_user.hearth_spell_buttons.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    button.destroy!
    announce_hearth_change
    head :no_content
  end

  # POST /familiar/hearth/spell_buttons/order — the buttons in the order they were
  # dragged into. Only the owner's own buttons move; any not named keep theirs.
  def order_hearth_spell_buttons
    ids = Array(params[:ids]).map(&:to_i)
    buttons = current_user.hearth_spell_buttons.where(id: ids).index_by(&:id)
    HearthSpellButton.transaction {
      ids.each_with_index { |id, index| buttons[id]&.update!(sort_order: index) }
    }
    announce_hearth_change
    head :no_content
  end

  # POST /familiar/hearth/spells/:id/press — cast a spell button's spell, the way
  # tapping it on its own page does: with `execute: true` in its input, as the
  # spell's own owner (so a shared spell keeps the right account's reach). The cast
  # is async — the hearth button is a fire-and-forget control, and the spell posts
  # its own feedback (the rings, a monitor relabel, a sound) through the hearth's
  # live feeds, not through this response.
  def press_hearth_spell
    button = hearth_spell_buttons_scope.find_by(id: params[:id])
    return head(:not_found) if button.nil?

    spell = button.spell
    return head(:unprocessable_entity) if spell.nil?

    # Cast as the spell's own owner (a shared button is a household member's, and
    # it keeps that account's reach), while auth_id records the person who
    # actually tapped — the same split the whole hearth uses. `hearth_id` is the
    # hearth it was pressed on, so a timer the spell starts shows there.
    #
    # A queued press can arrive twice when its answer was lost, and casting twice
    # is its own surprise, so a repeat of the same press does nothing. One sent
    # late runs late, and says when it was pressed (`pressed_at`).
    return head(:ok) unless HearthSync.first_press?(params[:client_mutation_id], kind: :spell)

    hearth = Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    pressed = hearth_press_time(nil) if params[:client_pressed_at].present?
    input = {
      "execute"    => true,
      "hearth_id"  => hearth&.id,
      "pressed_at" => pressed&.iso8601,
    }.compact
    ::Arcana::Casting.async_call(spell.user, spell.code, input, spell: spell, auth: :cast, auth_id: current_user.id)
    head :ok
  end

  # PATCH /familiar/hearth/tag — which group of chores this thread's hearth watches.
  # Its own action rather than a key in #update_conversation's merged bag so
  # that a tag is checked against what the household actually files things
  # under before it is stored: a typo'd tag is a hearth that is permanently
  # empty, and nothing on the screen would say why.
  def set_hearth_tag
    convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    # Accepts the full set the hearth should watch (`tags`), and a lone `tag` still
    # for anything that speaks the old single-group language.
    wanted = GroupTaggable.normalize(params[:tags].presence || params[:tag])
    # A group the hearth already watches stays settable, even one nothing has
    # been sent to since.
    known = hearth_tag_names | convo.chore_tags
    unknown = wanted.reject { |t| known.any? { |k| k.casecmp?(t) } }
    if unknown.any?
      return render(json: { error: "unknown_tag", tags: known }, status: :unprocessable_entity)
    end

    convo.chore_tags = wanted
    convo.save!
    # Tell every open copy of this hearth the watched set changed, so the other
    # one on the wall (or a phone looking at the same hearth) re-scopes its chores,
    # rings, sounds and omens live instead of drifting until a reload.
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, chore_tags: convo.chore_tags }
  end

  # POST /familiar/hearth/hidden — the search for what this hearth keeps off (see
  # Chore.hearth_hidden). A search that can't be read is refused with the reason
  # rather than stored, since it would hide nothing and say nothing about why.
  def set_hearth_hidden
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    filter = params[:filter].to_s.strip
    problems = Chore.hearth_hidden_terms(filter).flat_map { |term|
      Chore.query(term)
      Chore.search_notes.map { |note| "#{term}: #{note}" }
    }
    return render(json: { error: problems.join("; ") }, status: :unprocessable_entity) if problems.any?

    convo.hidden_chore_filter = filter
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, hidden_filter: convo.hidden_chore_filter }
  end

  # POST /familiar/hearth/shared — open a hearth to the household, or close it again.
  # Scoped to the viewer's OWN hearths, so only the owner manages sharing: a
  # member looking at a shared hearth carries no control to un-share it. Broadcasts
  # like the tag change so an open index redraws the badge live.
  def set_hearth_shared
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    shared = ActiveModel::Type::Boolean.new.cast(params[:shared])
    convo.metadata = convo.metadata.to_h.merge("shared" => shared)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, shared: convo.shared? }
  end

  # POST /familiar/hearth/chore_dreams — whether the hearth's pet dreams of its hot
  # chores now and then, and at what pace (Familiar::HearthDream): how often it
  # draws, the chance a draw shows nothing, the rest after a dream and its
  # quiet hours (a blank hour clears them). Each is optional. Owner-only like
  # sharing; broadcast so every open copy of the hearth follows.
  def set_hearth_chore_dreams
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    changes = {}
    changes["chore_dreams"] = ActiveModel::Type::Boolean.new.cast(params[:on]) if params.key?(:on)
    Conversation::DREAM_PACE_KEYS.each do |name, (key, allowed)|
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

  # POST /familiar/hearth/list — connect one of the owner's lists to the hearth (a
  # blank list disconnects it), and set when checked items leave and which
  # items count as high and very high (Familiar::HearthList). Owner-only.
  def set_hearth_list
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    Familiar::HearthList.save!(
      convo,
      list_id:     params[:list_id],
      clear_after: params[:clear_after],
      very_high:   params[:very_high],
      high:        params[:high],
    )
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, list: Familiar::HearthList.wire(convo) }
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  # POST /familiar/hearth/list_items/:id/check — a press on a list circle: checks the
  # item off its list, as of when it was pressed. DELETE puts it back. Anyone
  # who can open the hearth, on the item of the list that hearth shows.
  def check_hearth_list_item
    convo, item = hearth_list_item
    return head(:not_found) if item.nil?

    Interaction.current&.describe("check off #{item.name}")
    unless item.deleted?
      item.update!(deleted_at: hearth_pressed_at(params[:client_checked_at]))
      item.notify_arcana(:removed)
    end
    render json: { item: Familiar::HearthList.item_wire(convo, item) }
  end

  def uncheck_hearth_list_item
    convo, item = hearth_list_item
    return head(:not_found) if item.nil?

    Interaction.current&.describe("put back #{item.name}")
    if item.deleted?
      item.update!(deleted_at: nil)
      item.notify_arcana(:added)
    end
    render json: { item: Familiar::HearthList.item_wire(convo, item) }
  end

  # POST /familiar/pat — the pet was tapped (Familiar::Pat). Any Familiar thread of
  # the viewer's own, or a hearth they may open: a household member tapping a
  # shared hearth's pet gets the same laugh, and puts its dream away for
  # everyone looking at it.
  def pat_familiar
    convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
    convo ||= Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    render json: Familiar::Pat.call(convo)
  end

  # POST /familiar/hearth/doer — who a chore pressed on this hearth is done by:
  # `doer` is a household member's id (the person who uses the hearth), "ask"
  # (nobody yet, and the owner is asked who it was), or blank for whoever's
  # signed in. Owner-only, broadcast like the other switches.
  def set_hearth_doer
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    ask = params[:doer].to_s == "ask"
    id = params[:doer].to_i
    return head(:unprocessable_entity) if id.nonzero? && current_user.chore_household_user_ids.exclude?(id)

    convo.metadata = convo.metadata.to_h.merge("ask_who" => ask, "doer_id" => id.nonzero?)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, doer: hearth_doer_value(convo) }
  end

  # POST /familiar/hearth/pins — the chores pinned to this hearth, as the full ordered
  # set. Owner-only like the other knobs; a chore the owner can't see is
  # dropped rather than stored.
  def set_hearth_pins
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    convo.pinned_chore_ids = Array(params[:chore_ids])
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, chore_ids: convo.pinned_chore_ids }
  end

  # POST /familiar/hearth/members — which household members' chores this hearth shows.
  # Owner-only (own hearths), ids confined to the household, broadcast like the
  # tag change so the hearth re-scopes its chores live. An empty set is valid: the
  # hearth then shows only the general household chores.
  def set_hearth_members
    convo = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    wanted = Array(params[:member_ids]).map(&:to_i).uniq & current_user.chore_household_user_ids
    convo.metadata = convo.metadata.to_h.merge("hearth_members" => wanted)
    convo.save!
    broadcast_convo_change(convo, :updated)
    render json: { ok: true, member_ids: wanted }
  end

  # POST /familiar/chore_cheer — the small encouraging line over a chore just
  # ticked off on a hearth, and the face that goes with it.
  #
  # Its own call rather than something the completion returns, so the chores
  # controller stays ignorant of Familiar and a cheer that fails cannot cost a
  # completion. No model turn: this is a canned line in the pet's own register
  # (Familiar::VoiceLines), which is what "nothing big or fancy" asks for, and the
  # face moves FIRST so the expression is there as the words land - the same
  # ordering Familiar::Rituals#run! uses.
  def chore_cheer
    convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    kind = params[:kind].to_s == "wake" ? :wake_yawn : :chore_done
    chore = current_user.accessible_chores.find_by(id: params[:chore_id])
    # The SHORT name when it has one: these land on a wall in one line, and
    # the short name is what the circle the person just pressed says.
    said = chore && (chore.short_name.presence || chore.name)
    line = Familiar::VoiceLines.pick(
      convo.familiar_theme, kind,
      avoid: convo.familiar_expression, name: said.to_s
    )
    Familiar::ExpressionState.wear(convo, line[:mood]) if line[:mood]
    render json: { say: line[:text], mood: line[:mood] }
  end

  # Point the wall at a thread. Its own action rather than a metadata write
  # through #update_conversation, because setting one is also unsetting
  # whichever was pinned before — one write, one fact.
  def pin_kiosk_conversation
    convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    Conversation.pin_kiosk!(convo)
    render json: convo.as_wire
  end

  # Point everything self-initiated at a thread. Its own action rather than a
  # metadata write through #update_conversation for the same reason the kiosk
  # pin is: setting one is also unsetting whichever was marked before, and that
  # has to be one write of one fact.
  def pin_primary_conversation
    convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
    return head(:not_found) if convo.nil?

    # Read BEFORE the write, because pin_primary! is what clears the old flag —
    # asking afterwards always answers false.
    previous   = Conversation.primary_for(current_user)
    was_marked = previous&.primary?
    Conversation.pin_primary!(convo)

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
    # Signed ids for images the client already pushed to /familiar/uploads. An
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
    # A "." only counts as a slash command for a verb we know — in a Familiar
    # thread everything else after one is for Incantation, and MessageIntake owns
    # that split so the Mac CLI reaches the same answer without coming through
    # here. Elsewhere Incantation is reached by name, with `/j`.
    handled = (
      if MessageIntake.slash_command?(body)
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
    # Which device sent it, so a talent acting on "make the text smaller" changes
    # the screen they said it on (see Familiar::Talents set_font_size).
    metadata[:device] = familiar_device

    # Which message this is a reply to, if they long-pressed one. It rides in
    # `metadata` so the offline queue carries it through a reload for free, but
    # it is lifted OUT of the merge above: what ends up stored is the resolved
    # quote block MessageIntake stamps, not a bare client-supplied id.
    # The client sends the whole descriptor - id, author, excerpt - because its
    # optimistic bubble has to draw the quote before any echo comes back. Only
    # the id is taken: the rest is client-controlled, and what gets stored is
    # the block MessageIntake builds by reading the row itself.
    reply_to = reply_to_param(incoming_meta)

    # Prefer the client-typed timestamp for `created_at` so a burst of
    # rapid sends stays in the user's typing order even when the network
    # delivers them to the server out of order. Fallback to Time.current
    # for callers that don't send one (or garbage).
    created = client_ts_from(params[:client_ts]) || Time.current

    # The stash capture, the timer fast path, the sleep queue and the dispatch
    # all live in MessageIntake so the Mac CLI (/webhooks/familiar/say) puts a
    # message in by exactly the same door.
    message = MessageIntake.call(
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
  # image, or 3D model file (ModelFiles), here (multipart) BEFORE the message send. We stash it as a loose
  # ActiveStorage blob and hand back a signed id; the subsequent JSON
  # create_message carries those ids in `attachment_signed_ids`, which keeps the
  # offline outbound queue a plain-JSON contract (signed ids are strings; File
  # objects don't survive localStorage). The blob stays unattached until a
  # message claims it — a picked-then-removed image, or a send that's abandoned
  # or fails, leaves one behind, and ActiveStorageSweepWorker reclaims those.
  def uploads
    models, pictures = Array(params[:files]).compact_blank.partition { |file|
      ModelFiles.accepts?(file.original_filename)
    }
    refused = models.filter_map { |file| ModelFiles.rejection(file) }.first
    return render(json: { error: refused }, status: :unprocessable_entity) if refused

    # With nothing at all, the image door is the one that says so.
    images = ImageIntake.call(pictures) if pictures.any? || models.empty?
    return render(json: { error: images.error }, status: :unprocessable_entity) if images && !images.ok?

    blobs = models.map { |file| ModelFiles.store(io: file, name: file.original_filename) }
    blobs = images.blobs + blobs if images
    render json: { attachments: blobs.map { |b| blob_wire(b) } }, status: :created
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

  # Cancel a message the user queued while Familiar was asleep, before it
  # drains. Only :queued messages are cancellable — anything already
  # dispatched (sent/delivered) is out of the user's hands.
  def delete_message
    message = current_user.messages.find_by(id: params[:id])
    return head(:not_found) if message.nil?
    return head(:unprocessable_entity) unless message.queued?

    conversation_id = message.conversation_id
    message.destroy!
    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message_deleted, message_id: params[:id].to_i, conversation_id: conversation_id },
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
    message = current_user.messages.find_by(id: params[:id])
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
  # to learn nothing has changed. `Familiar::Outage.retry!` is the thing that
  # actually re-tests the provider, and it's one tap away in Slack.
  def retry_message
    message = current_user.messages.find_by(id: params[:id])
    return render(json: { errors: ["that message isn't yours"] }, status: :not_found) if message.nil?
    return render(json: { errors: ["that one didn't fail"] }, status: :unprocessable_entity) unless message.failed?
    return render(json: { errors: ["that's not yours to send"] }, status: :unprocessable_entity) unless message.outbound?

    message.update!(state: :pending, metadata: message.metadata.to_h.except("failure"))
    MessageIntake.redispatch!(message)

    render json: { ok: true, message: message.reload.as_wire }
  end

  # A spoken message taken back because they kept talking: the client sends it
  # again with the new words on the end. `withdrawn: false` means Familiar had
  # already acted on it, and the new words go as a message of their own.
  def withdraw_message
    message = current_user.messages.outbound.find_by(id: params[:id])
    return render(json: { withdrawn: false }, status: :not_found) if message.nil?

    render json: { withdrawn: Familiar::Withdrawal.withdraw!(message) }
  end

  # One of the hands-free settings: a phrase list or the pause length.
  def voice
    return head(:forbidden) unless current_user&.familiar_access?

    current_user.set_familiar_voice(params[:kind], params[:value])
    current_user.save!
    render json: { voice: current_user.familiar_voice }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  # Notes taken out loud in a hands-free session (Familiar::VoiceNotes): a line
  # added as it's said, the last one taken back, or the notes ended and sent
  # off to be summarized. Found by the session's id after the first line.
  #
  # A line is never turned away for its thread: one sent late, after the
  # thread was archived or deleted, goes to their primary Familiar thread instead,
  # so what was said is kept somewhere they'll see it.
  def voice_notes
    session = params[:session].to_s
    return head(:unprocessable_entity) if session.blank?

    case params[:verb].to_sym
    when :add
      convo = current_user.conversations.active.familiar.find_by(id: params[:conversation_id])
      convo ||= Conversation.primary_for(current_user)
      return head(:not_found) if convo.nil?

      message = Familiar::VoiceNotes.add!(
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
      render json: { removed: Familiar::VoiceNotes.undo!(user: current_user, session:) }
    when :finish
      message = Familiar::VoiceNotes.finish!(user: current_user, session:)
      render json: { summarizing: message.present? && Familiar::VoiceNotes.lines_of(message).any? }
    end
  end

  # The notes a summary was written from, line by line, for its "Raw notes"
  # button.
  def voice_notes_raw
    message = current_user.messages.find_by(id: params[:id])
    return head(:not_found) unless Familiar::VoiceNotes.notes?(message)

    audio = VoiceNoteAudio.for_notes(message).with_attached_file.select { |piece| piece.file.attached? }
    render json: {
      lines:     Familiar::VoiceNotes::Lines.raw(message),
      recording: Familiar::VoiceNotes::Recording.raw(message),
      audio:     audio.map { |piece|
        {
          url:        rails_blob_path(piece.file, disposition: :inline),
          started_at: piece.started_at.iso8601(3),
          duration:   piece.duration,
        }
      },
    }
  end

  # A tapback on any message in your own thread — theirs, yours, Familiar's, a talent
  # receipt. Toggling: the same one again takes it back off. Owning the message
  # is the whole gate. Where the message is half of a relay, both copies are
  # written and both owners broadcast, so it lands on the other person's screen
  # the same way the message did; everything else is one row and stays local.
  #
  # Deliberately inert beyond that — no turn is dispatched and Familiar is told
  # nothing, so reacting to something it said doesn't make it answer.
  def react_message
    message = current_user.messages.find_by(id: params[:id])
    return render(json: { errors: ["that message isn't yours"] }, status: :not_found) if message.nil?

    unless Familiar::Reactions.allowed?(params[:emoji], user: current_user)
      return render(json: { errors: ["that isn't something you can react with"] }, status: :unprocessable_entity)
    end

    reactions = Familiar::Reactions.react!(message: message, user: current_user, emoji: params[:emoji])
    # The row they pick from is most-recently-used, so it has just changed.
    render json: { ok: true, reactions: reactions, recents: Familiar::Reactions.recents_for(current_user.reload) }
  end

  # ---------- conversation management ----------

  def list_conversations
    convos = current_user.conversations.active.not_hearth.ordered.to_a
    render json: {
      conversations: convos.map(&:as_wire),
      # An eval thread is listed but never landed on — a `bx rails familiar:eval` run
      # leaves it newest, and opening the app into it would be a surprise.
      default_id:    (convos.detect { |c| !c.eval? } || Conversation.default_for(current_user)).id,
      # RESOLVED, not the raw flag: an unmarked account still has a primary (the
      # first familiar thread), and which one that is takes the whole list to
      # answer. Sending it means the rule lives in one place rather than being
      # re-derived in JavaScript.
      #
      # Answered from the rows already loaded above. This endpoint runs on every
      # open, refresh and reconnect, and `primary_for` would go back to the
      # database for a list that is sitting right there.
      primary_id:    Conversation.primary_among(convos)&.id,
    }
  end

  # Directories a claude/bash thread could start in, for the picker on the
  # new-conversation modal. Reported by each Mac and cached (see
  # MacWorkspaces), so this answers while the Mac is asleep. The list is the
  # one from the Mac the chosen mode runs on, since the other one's repos
  # aren't there.
  def workspaces
    machine = params[:machine].to_s.presence_in(Conversation.machines.keys)&.to_sym
    machine ||= Conversation.machine_for(params[:mode])
    limit   = (params[:limit] || 20).to_i.clamp(1, 100)
    render json: {
      paths:       MacWorkspaces.search(params[:q], machine: machine, limit: limit),
      default:     MacWorkspaces::DEFAULT,
      reported_at: MacWorkspaces.reported_at(machine)&.iso8601,
    }
  end

  def create_conversation
    # Familiar-only members can never spin up a claude/bash/speak thread.
    mode = familiar_only? ? :familiar : normalized_mode(params[:mode])
    name = params[:name].to_s.strip.presence

    convo = current_user.conversations.create!(
      name:            name,
      mode:            mode,
      last_message_at: Time.current,
      metadata:        starting_cwd(mode).merge(starting_permission(mode)),
      **requested_machine(mode),
      **requested_theme(mode),
    )
    broadcast_convo_change(convo, :created)
    # An empty thread with a name on it says nothing about what to ask for, so
    # the pet opens by saying who it is and what this person can hand over.
    # No-ops on every other mode and on any thread that already has a message
    # in it - see Familiar::Intro.
    Familiar::Intro.start!(convo)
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
    convo = current_user.conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    convo.mark_read!
    # The socket reaches only screens that are running. A closed app keeps its
    # badge until it is opened or the next notification carries a new count:
    # a push that only clears it shows nothing, and iOS revokes a subscription
    # for those (see WebPushNotifications.send_to).
    broadcast_convo_read(convo)
    unread_total = Conversation.unread_total_for(current_user)
    # A native push CAN be silent, so the phone app is told: the badge drops to
    # the new total and this thread's notifications leave the tray.
    AppConversationReadWorker.perform_async(current_user.id, convo.id) if AppPush.any_for?(current_user, :familiar)
    render json: {
      id:           convo.id,
      unread_count: 0,
      unread_total: unread_total,
    }
  end

  # Keys a running shell bubble offers, as the Mac names them.
  SHELL_KEYS = %w[enter ctrl_c ctrl_d tab].freeze

  # A key tapped on a running shell bubble, passed to the Mac the thread runs on.
  def shell_key
    convo = current_user.conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil? || !convo.mac?

    key = params[:key].to_s.presence_in(SHELL_KEYS)
    return head(:unprocessable_entity) if key.nil?

    pressed = MacAgent.shell_key(conversation_id: convo.id, key: key.to_sym, machine: convo.machine)
    render json: { ok: pressed }
  end

  def update_conversation
    convo = current_user.conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    attrs = {}
    attrs[:name]     = params[:name].to_s.strip.presence if params.key?(:name)
    attrs[:archived] = ActiveModel::Type::Boolean.new.cast(params[:archived]) if params.key?(:archived)
    # The wall picker sets which companion wears this thread. A known theme only
    # (an unknown one would land the thread on a pet with no art); the reset to a
    # neutral face mirrors the `/familiar <pet>` command, so a switched pet doesn't
    # keep the old one's expression.
    if params.key?(:familiar_theme)
      theme = params[:familiar_theme].to_s.downcase
      if Familiar::Themes.keys.map(&:to_s).include?(theme) && convo.familiar?
        attrs[:familiar_theme]      = theme
        attrs[:familiar_expression] = "neutral"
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
    convo = current_user.conversations.find_by(id: params[:id])
    return head(:not_found) if convo.nil?

    convo.update!(archived: true)
    broadcast_convo_change(convo, :archived)
    head :no_content
  end

  # List the Mac's Claude Code sessions for the current conversation's cwd.
  # Powers the "adopt existing session" picker so the user can wire a Familiar
  # conversation to an already-running session by name.
  def claude_sessions
    return head(:not_found) unless current_user.me?
    return head(:not_found) unless MacAgent.respond_to?(:list_claude_sessions)

    convo = resolve_conversation
    return head(:not_found) if convo.nil?

    result = MacAgent.list_claude_sessions(conversation_id: convo.id, machine: convo.machine)
    render json: { sessions: result || [] }
  end

  # The × on an action card. Put away without an answer, so nothing runs - the
  # card stops waiting at the bottom of the thread and settles into it.
  def dismiss_action
    action = current_user.conversation_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action.nil?
    return head(:conflict) unless action.dismiss!

    broadcast_action_message(action)
    render json: action.reload.as_wire
  end

  # A form rebuilding itself as it's shown, or on its refresh button. The
  # repaint goes out on the channel like any other message update.
  def refresh_action
    action = current_user.conversation_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action&.talent_name != Familiar::FormAction::TALENT_NAME

    message = Familiar::FormAction.refresh!(action)
    return head(:conflict) if message.nil?

    render json: { message: message.as_wire }
  end

  # PWA button tap → records the decision on ConversationAction, updates the
  # message state, broadcasts the update, and pings the Mac's decision
  # hook so any waiting Claude Code PreToolUse hook wakes up.
  def respond_action
    action = current_user.conversation_actions.find_by(request_id: params[:request_id])
    return head(:not_found) if action.nil?

    # Familiar proposal checklists are incremental: each checkbox tap executes
    # that one proposal and leaves the rest live, so the action stays pending
    # across taps instead of being a single all-or-nothing decision. Its own
    # path below; the standard apply_decision! flow (decide once -> decided,
    # cancel the unchecked) is the wrong shape for it.
    return respond_familiar_proposals(action) if action.talent_name == "familiar_proposals"

    # A relayed cross-user question. The tapped option(s) are the recipient's
    # answer; record it and hand it back to the asker's companion.
    return respond_familiar_relay(action) if action.talent_name == "familiar_relay_answer"

    # The reminders management list: tapping × cancels a row's reminder/lookout,
    # Undo restores it. Not a decision-recording flow — its own tiny path.
    return respond_familiar_reminders(action) if action.talent_name == Familiar::ReminderList::TALENT_NAME

    # A "which one did you mean" card. The tapped option carries the exact
    # record, so the original call is rebuilt with it and run - no model turn,
    # because the answer was decided the moment they pressed it.
    if action.talent_name == Familiar::Disambiguation::TALENT_NAME
      return respond_familiar_pick(action)
    end

    # An editable form. Unlike every other shape here, this posts VALUES rather
    # than row ids, so it can't lean on the id-lookup safety the others get for
    # free — Familiar::FormAction rebuilds the field list from the talent and
    # validates against that, never against what the browser sent back.
    return respond_familiar_form(action) if action.talent_name == Familiar::FormAction::TALENT_NAME

    # Buttons a spell put under a Familiar message. By id, so a stale or forged
    # value can only ever name a button the message really offered.
    return respond_familiar_message_buttons(action) if action.talent_name == Familiar::MessageButtons::TALENT_NAME

    # Approve on a feature request's card: the same buttons, settled in Rails.
    if action.talent_name == Familiar::FeatureRequests::TALENT_NAME
      return respond_familiar_message_buttons(action, Familiar::FeatureRequests)
    end

    # How to listen to a call the Mac noticed: the answer goes back to it.
    return respond_familiar_message_buttons(action, Familiar::CallAsk) if action.talent_name == Familiar::CallAsk::TALENT_NAME

    # A choice on a Claude Code prompt a build stopped on: the Mini presses it.
    if action.talent_name == FeatureBuilder::QuestionCard::TALENT_NAME
      return respond_familiar_message_buttons(action, FeatureBuilder::QuestionCard)
    end

    return head(:conflict) unless action.pending?

    value = params[:value]
    if action.multi_select
      value = Array(value).map(&:to_s)
    end

    action.apply_decision!(value: value, source: :user)

    if action.message
      MonitorChannel.broadcast_to(current_user, {
        id:      MONITOR_CHANNEL,
        channel: MONITOR_CHANNEL,
        data:    { kind: :message, message: action.message.reload.as_wire },
      })
    end

    # Familiar's checkbox actions are grouped proposals; hand off to the
    # executor which runs each checked talent and posts a receipt bubble.
    if action.talent_name == "familiar_proposals"
      Familiar::ProposalExecutorJob.perform_later(action.id)
    end

    # The button on a work/break card — either "start the next one" or "done
    # early", and TimerCycle reads the decision to tell which. Started HERE
    # rather than on a schedule, so the next block begins when they actually
    # came back to it, and `apply_decision!` above is what makes a second tap
    # impossible, since the action stops being pending.
    Familiar::TimerCycle.tapped!(action) if action.talent_name == Familiar::TimerCycle::TALENT_NAME

    # Again / Done / Skip on a rotation that just rang. Same reasoning as the
    # line above: the answer decides whether another round starts, and the
    # decision recorded above is what makes a second tap impossible.
    Familiar::RotationTimer.tapped!(action) if action.talent_name == Familiar::RotationTimer::TALENT_NAME

    # Fire-and-forget notification to the Mac so a blocked hook can
    # unblock. Silent on failure — the hook will time out and deny.
    #
    # The payload is read HERE, on the request's own connection. The previous
    # `executor.wrap` only released the connection when the block finished, so
    # a thread that read the record and then hung on an unreachable Mac pinned
    # a pooled connection for the whole timeout. Handing the thread plain data
    # means it never checks one out at all.
    decision_payload = MacAgent.action_decision_payload(action)
    machine          = action.conversation.machine
    Thread.new {
      MacAgent.notify_action_decision(decision_payload, machine: machine)
    }

    # For Incantation-mode clarifications, the tap ALSO fires the chosen
    # value as a fresh Incantation command in the same conversation.
    if action.speak?
      chosen = Array(value).first.to_s
      if chosen.present?
        followup = action.conversation.messages.create!(
          user:      current_user,
          direction: :outbound,
          state:     :sent,
          body:      chosen,
          metadata:  { source: :button, action_request_id: action.request_id },
        )
        broadcast(followup)
        SpeakWorker.perform_async(followup.id)
      end
    end

    render json: action.as_wire
  end

  # Incremental checkbox tap on a Familiar proposal checklist. `value` is the id
  # (or ids) the user just checked; the executor runs those and leaves every
  # other row pending. No Mac decision-notify (no blocked hook waits on these)
  # and no destructive apply_decision! — the action stays live until all rows
  # are resolved or it expires. Repeat/overlapping taps are idempotent.
  # One press: record it, show the answer to everyone it settles, then invoke
  # what the button names.
  # `handler` is what the buttons belong to: it names the button pressed and
  # does what it says.
  def respond_familiar_message_buttons(action, handler=Familiar::MessageButtons)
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
  def respond_familiar_form(action)
    values = params[:form]
    values = values.permit!.to_h if values.respond_to?(:permit!)
    # `action_key`, not `action` — Rails owns that param. Names which footer
    # button was tapped; blank is the submit.
    result = Familiar::FormAction.submit!(action, values: values, key: params[:action_key])

    return render json: action.reload.as_wire if result[:ok]

    render json: { errors: Array(result[:errors]) }, status: :unprocessable_entity
  end

  def respond_familiar_proposals(action)
    # A list card's rows tick and untick as often as they like, each one
    # settled here rather than in a job so a quick run of taps can't outpace it.
    if params[:toggle].present? && Familiar::ListChecklist.card?(action)
      return head(:conflict) unless action.pending? &&
        (action.expires_at.nil? || action.expires_at.future?)

      checked = ActiveModel::Type::Boolean.new.cast(params[:checked]) == true
      Familiar::ListChecklist.check!(action, params[:toggle].to_i, checked)
      return render json: action.reload.as_wire
    end

    # Uncheck-to-dispel on a Level-2 (already-executed) row. Allowed even once
    # the action is decided — dispelling a done row isn't gated on pending state.
    if params[:dispel].present?
      begin
        Familiar::ProposalExecutor.dispel!(action.id, params[:dispel].to_i)
      rescue Dispel::Blocked
        # The row now carries the reason, and stays ticked.
      end
      return render json: action.reload.as_wire
    end

    # Ticking a dispelled row back on recasts what it did.
    if params[:recast].present?
      begin
        Familiar::ProposalExecutor.recast!(action.id, params[:recast].to_i)
      rescue Dispel::Blocked
        # The row now carries the reason, and stays unticked.
      end
      return render json: action.reload.as_wire
    end

    # Tapping an EXPIRED row: reissue it as a fresh checklist so the person
    # doesn't have to re-type the request. Allowed regardless of expiry (that's
    # the whole point).
    if params[:reissue].present?
      btn = Array(action.buttons).find { |b| b["id"].to_i == params[:reissue].to_i }
      Familiar::ProposalBuilder.reissue(user: current_user, conversation: action.conversation, button: btn) if btn
      return render json: action.as_wire
    end

    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    ids = Array(params[:value]).map(&:to_i).reject(&:zero?)
    Familiar::ProposalExecutorJob.perform_later(action.id, ids) if ids.any?

    render json: action.as_wire
  end

  # They picked which record they meant. Idempotent through `apply_decision!`,
  # which stops being pending on the first tap — so a double tap can't run the
  # talent twice.
  def respond_familiar_pick(action)
    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    chosen = Array(params[:value]).first.to_s
    # By VALUE, never by index: the button posts back what it was rendered
    # with, and looking it up here is what keeps a stale card from running
    # something the row no longer says.
    button = Array(action.buttons).find { |b| b["value"].to_s == chosen }
    return head(:unprocessable_entity) if button.nil?

    action.apply_decision!(value: chosen, source: :user)
    Familiar::Disambiguation.chose!(action, button)
    broadcast_action_message(action)

    render json: action.reload.as_wire
  end

  def broadcast_action_message(action)
    return if action.message.nil?

    MonitorChannel.broadcast_to(current_user, {
      id:      MONITOR_CHANNEL,
      channel: MONITOR_CHANNEL,
      data:    { kind: :message, message: action.message.reload.as_wire },
    })
  end

  # A tap on the reminders management list. `cancel` takes a row off (cancels
  # its reminder/lookout), `restore` puts one back. Row lookups + record edits
  # happen in Familiar::ReminderList, which re-broadcasts the updated list.
  def respond_familiar_reminders(action)
    if params[:restore].present?
      Familiar::ReminderList.restore!(action, params[:restore].to_i)
    elsif params[:cancel].present?
      Familiar::ReminderList.cancel!(action, params[:cancel].to_i)
    end

    render json: action.reload.as_wire
  end

  # The recipient tapped an answer on a relayed cross-user question. Map the
  # checked option(s) to the answer, record it, and relay it back to whoever
  # asked. Idempotent: a question already answered just re-renders.
  def respond_familiar_relay(action)
    return head(:conflict) unless action.pending? &&
      (action.expires_at.nil? || action.expires_at.future?)

    ids = Array(params[:value]).map(&:to_i).reject(&:zero?)
    Familiar::CompanionRelay.answer_from_action(action, ids) if ids.any?

    render json: action.as_wire
  end

  # How big the thread's text renders on THIS device (see #familiar_device). Kept
  # on the server rather than in localStorage so Familiar can change it too
  # ("make the text bigger"), for the device that asked.
  def font_scale
    return head(:forbidden) unless current_user&.familiar_access?

    current_user.set_familiar_size(:font_scale, params[:scale], device: familiar_device)
    current_user.save!
    render json: { scale: current_user.familiar_font_scale(familiar_device) }
  end

  # How big the pet is drawn on this device. Same shape as font_scale.
  def pet_scale
    return head(:forbidden) unless current_user&.familiar_access?

    current_user.set_familiar_size(:pet_scale, params[:scale], device: familiar_device)
    current_user.save!
    render json: { scale: current_user.familiar_pet_scale(familiar_device) }
  end

  # Whether Affirmation is one of the rows in the actions list. Same shape as
  # font_scale and for the same reason: a preference about what Familiar offers
  # belongs to the person rather than to one browser.
  def affirmation_action
    return head(:forbidden) unless current_user&.familiar_access?

    current_user.familiar_affirmation = params[:on]
    current_user.save!
    render json: { on: current_user.familiar_affirmation? }
  end

  # Whether this wall surface rings and shows Familiar's timers, so one screen can
  # be silenced without quieting the chat. A hearth holds its own switch, which
  # anyone who can open it may flip; the kiosk's is the person's.
  def timer_alerts
    return head(:forbidden) unless current_user&.familiar_access?

    surface = params[:surface].to_s
    return set_hearth_timer_alerts if surface == "hearth"
    return head(:unprocessable_entity) unless User::FAMILIAR_TIMER_ALERT_SURFACES.include?(surface)

    current_user.set_familiar_timer_alerts(surface, params[:on])
    current_user.save!
    render json: { surface: surface, on: current_user.familiar_timer_alerts?(surface) }
  end

  # Long-lived PWAs eventually outlive the CSRF token baked into the
  # initial shell.
  def csrf
    return head :forbidden unless familiar_accessible?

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

  # A draft's link, the one written into a PR or a reply in place of its id:
  # the thread its card is in, at the card. The Familiar app asks for JSON so it
  # can open the card without leaving the page; anywhere else gets the page.
  def spell_draft
    draft = current_user.spell_drafts.find(params[:id])
    card = Scribe::Card.messages(draft).order(:id).last
    target = {
      conversation_id: card&.conversation_id || Scribe::Card.conversation_for(draft)&.id,
      message_id:      card&.id,
    }.compact

    respond_to { |format|
      format.json { render json: target }
      format.any {
        redirect_to familiar_root_url(subdomain: :familiar, **target), allow_other_host: true
      }
    }
  end

  # Approve, Reject and Dispel on a drafted Arcana change's card. The card repaints
  # itself from the draft, so the answer is only whether it took.
  def decide_spell_draft
    draft = current_user.spell_drafts.find(params[:id])
    case params[:verb]
    when "approve" then Scribe.approve!(draft)
    when "reject"  then Scribe.reject!(draft)
    when "dispel"  then Scribe.dispel!(draft)
    end
    render json: { ok: true, status: draft.reload.status }
  rescue ArgumentError => e
    render json: { ok: false, error: e.message }, status: :conflict
  end

  # The whole job for a QR label's card, for the Familiar app to stream to the printer.
  def label_print_job
    message = LabelPrinter::Card.find!(current_user, params[:id])
    render json: { job: Base64.strict_encode64(LabelPrinter::Card.job(message)) }
  end

  # A label printed, or the card put away. The card repaints itself from its message.
  def label_print_press
    message = LabelPrinter::Card.find!(current_user, params[:id])
    case params[:verb]
    when "printed" then LabelPrinter::Card.printed!(message)
    when "close"   then LabelPrinter::Card.close!(message)
    end
    render json: { ok: true, printed: message.metadata["printed"].to_i }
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
  # text and Familiar sizes). Every browser, and the web view inside each install
  # of the app, keeps its own cookie jar, so one long-lived cookie names it.
  def familiar_device
    @familiar_device ||= (
      cookies.permanent[:familiar_device].presence || SecureRandom.hex(8).tap { |key|
        cookies.permanent[:familiar_device] = key
      }
    )
  end

  # A press on a hearth is its own source, so a dispel can say where it came from.
  def interaction_source
    HEARTH_PRESSES.include?(action_name) ? :hearth : super
  end

  # A hearth's own timer switch (see #timer_alerts).
  def set_hearth_timer_alerts
    hearth = Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    return head(:not_found) if hearth.nil?

    on = ActiveModel::Type::Boolean.new.cast(params[:on]).present?
    hearth.update!(metadata: hearth.metadata.to_h.merge("timer_alerts" => on))
    broadcast_convo_change(hearth, :updated)
    render json: { surface: :hearth, on: hearth.timer_alerts? }
  end

  # The hearth's own set for one thread: the RITUALS in its groups,
  # then the credit buttons, then the CHORES in its groups. A chore in ANY of
  # the watched groups qualifies. Serialized the same way /chores/today's chores
  # are so the circles out here read the same fields, with a `kind` tag telling
  # them apart. The action circles (rituals, then credit buttons) lead — they
  # are the one-press things reached for on the way past — and the chores, which
  # carry the day's state, follow. The three sort in separate spaces (a chore's
  # `sort_order`, a ritual's `position`), so there is no shared order to
  # interleave them by.
  #
  # No groups loads NOTHING rather than everything (bar its pins). A hearth
  # nobody has pointed at a group yet is empty and says so; filling it with
  # every chore in the house would look deliberate and be wrong.
  # The hearth's content is the OWNER's, shown to whoever opens it. On a hearth you
  # own that's just you; on a household member's shared hearth it's them — their
  # rituals, their spell buttons, the chores their hearth is set to show. Who's
  # looking (current_user) decides only who gets credit for a press, and that's
  # settled in the press endpoints, not here.
  def hearth_items_for(convo)
    return [] if convo.nil?

    # The connected list's items stand apart from the groups, after the pins.
    list_items = Familiar::HearthList.items(convo)
    tags = convo.chore_tags
    return list_items if tags.empty? && convo.pinned_chore_ids.blank?

    owner = convo.user
    day = @hearth_day || ChoreDay.current(owner)
    # "All" is every chore, whatever it is tagged; any other groups narrow by tag.
    wants_all = tags.any? { |t| t.casecmp?(HEARTH_ALL_TAG) }
    # A hearth with only pins has no groups to draw chores from.
    chore_items = tags.empty? ? [] : hearth_chore_items(convo, owner, tags, wants_all, day)
    # The hidden filter wins over the watched groups: a chore it matches stays off.
    if convo.hidden_chore_filter.present?
      hidden_ids = Chore.hearth_hidden(convo.hidden_chore_filter).pluck(:id).to_set
      chore_items = chore_items.reject { |item| hidden_ids.include?(item[:id]) }
    end
    chore_items = hearth_hot_weighted(hearth_pinned_first(convo, owner, chore_items, day), day)
    pinned_items, chore_items = chore_items.partition { |item| item[:pinned] }

    # Rituals and buttons come from the NAMED groups only — "All" is a chores-only
    # wildcard, so an all-chores hearth doesn't also sweep in every ritual.
    named = tags.reject { |t| t.casecmp?(HEARTH_ALL_TAG) }
    ritual_items = named.any? ? owner.rituals.for_hearth(named).map(&:hearth_item) : []
    credit_items  = named.any? ? hearth_credit_buttons_for(owner).for_hearth(named).includes(:chore).map(&:hearth_item) : []
    # "Cast this spell" buttons (the Whisper fed/quiet/nap/gone controls). Own
    # kind, cast on a press as the spell's owner — see HearthSpellButton.
    spell_items = named.any? ? owner.hearth_spell_buttons.for_hearth(named).includes(:spell).map(&:hearth_item) : []

    ritual_items + credit_items + spell_items + pinned_items + list_items + chore_items
  end

  HEARTH_CHORE_ORDER = Arel.sql("sort_order ASC NULLS LAST, id ASC").freeze

  # The chores a hearth shows, serialized and ordered.
  #
  # By default a hearth shows its OWNER's chores: the household chores they can
  # see, their own assigned ones (the long-standing behaviour, untouched). A
  # hearth can instead be set to show chosen members' chores — "the general
  # household chores plus the ones assigned to Chelsea, not mine". That reaches
  # past the owner's normal visibility (a member's personal chore the owner would
  # never see on their own), so it's deliberate, set per hearth, and serialized AS
  # each member — the Today-visible gate keys on the assignee, so a chore has to
  # be serialized by the person it's assigned to for it to count as theirs.
  def hearth_chore_items(convo, owner, tags, wants_all, day)
    assignees = hearth_assignees(convo)
    return hearth_owner_chore_items(owner, tags, wants_all, day) if assignees.nil?

    base = Chore.where(chore_household_id: owner.chore_household_id).active
    base = base.tagged(tags) unless wants_all

    # General household chores (assigned to nobody) show whoever the hearth is
    # set to; serialize them once, as the owner.
    unassigned = base.where(assigned_to_user_id: nil).order(HEARTH_CHORE_ORDER).to_a
    items = ChoreSerializerContext.for_user(owner, day: day)
      .serialize_all(unassigned).map { |c| c.merge(kind: :chore) }

    # Each chosen member's assigned chores, serialized as that member so the
    # assignee gate keeps them rather than dropping them as "someone else's".
    members = User.where(id: assignees).index_by(&:id)
    assignees.each do |mid|
      member = members[mid]
      next if member.nil?

      chores = base.where(assigned_to_user_id: mid).order(HEARTH_CHORE_ORDER).to_a
      ctx = ChoreSerializerContext.for_user(member, day: day)
      items += ctx.serialize_all(chores).map { |c| c.merge(kind: :chore) }
    end

    hearth_chores_ordered(items)
  end

  # The default chore set: the owner's accessible chores, serialized as the owner.
  def hearth_owner_chore_items(owner, tags, wants_all, day)
    scope = wants_all ? owner.accessible_chores : owner.accessible_chores.tagged(tags)
    chores = scope.order(HEARTH_CHORE_ORDER).to_a
    ctx = ChoreSerializerContext.for_user(owner, day: day)
    hearth_chores_ordered(ctx.serialize_all(chores)).map { |c| c.merge(kind: :chore) }
  end

  # Which members' assigned chores a hearth shows, or nil when it's never been set
  # (the default-to-owner path). An explicit empty list is a real answer — show
  # only the general household chores — so absent and empty aren't the same. Ids
  # are confined to the owner's household, so a stale or hand-written one can't
  # reach another house's chores.
  def hearth_assignees(convo)
    raw = convo.metadata.is_a?(Hash) ? convo.metadata["hearth_members"] : nil
    return nil if raw.nil?

    (Array(raw).map(&:to_i).uniq & convo.user.chore_household_user_ids)
  end

  # Chores on a hearth in the order Today ranks its scheduled chores: the chores
  # due today, then the carryovers. Due today ranks by priority, ties kept in
  # the Grid order (sort_order); carryovers by priority, then most recently due,
  # the ones with no derived due date last. A Dailies chore is an ordinary chore
  # here - its schedule decides whether it shows and where. Computed fresh every
  # time, so a reorder, a due date settling or a chore coming or going moves the
  # hearth as it moves Today.
  def hearth_chores_ordered(items)
    items = items.sort_by { |c| [c[:sort_order] || Float::INFINITY, c[:id]] }
    due, rest = items.partition { |c| c[:due_today] }
    sorted_due = due.sort_by.with_index { |c, i| [-hearth_priority_rank(c), i] }
    sorted_rest = rest.sort_by.with_index { |c, i|
      date = c[:scheduled_due_on]
      [-hearth_priority_rank(c), date.present? ? 0 : 1, date.present? ? -Date.iso8601(date).jd : 0, i]
    }
    sorted_due + sorted_rest
  end

  # Pinned chores lead the chores and the connected list, in their pinned order, whatever groups the
  # hearth watches and whether or not they're due — `pinned` is what keeps one on
  # the hearth when Today wouldn't show it. A pinned chore the groups also bring
  # shows once, in its pinned place.
  def hearth_pinned_first(convo, owner, chore_items, day)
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
  # hearth can draw among them the same way for its pet's dreams (see
  # Familiar::HearthDream).
  def hearth_hot_weighted(items, day)
    hot_ids = items.filter_map { |item| item[:id] if item[:hot_multiplier].present? }
    return items if hot_ids.empty?

    weights = ChoreDailyResetWorker.new.selection_weights(Chore.where(id: hot_ids).to_a, day)
    items.map { |item| weights.key?(item[:id]) ? item.merge(hot_weight: weights[item[:id]]) : item }
  end

  # none → 0 … critical → 4, the same ladder the Today page ranks priority by.
  # Unknown or missing reads as normal, matching the client's default.
  def hearth_priority_rank(item)
    %w[none low normal high critical].index(item[:priority].to_s) || 2
  end

  # The groups a hearth can watch: chore and credit-button tags are household-wide,
  # ritual tags and broadcast groups are the viewer's own, unioned and de-duped
  # case-insensitively so "Work" is offered once however it was typed.
  def hearth_tag_names
    names = (current_user.accessible_chores.tag_names +
      current_user.rituals.tag_names +
      hearth_credit_buttons.tag_names +
      Familiar::HearthFeedGroups.names(current_user)).uniq(&:downcase).sort_by(&:downcase)
    # "All" leads, and drops any real tag that happens to collide with it.
    [HEARTH_ALL_TAG] + names.reject { |n| n.casecmp?(HEARTH_ALL_TAG) }
  end

  # Credit buttons the viewer can see — their whole household's, since a shared
  # hearth shows the same buttons to everyone in the house. Empty when the viewer
  # has no household rather than raising, so a hearth still loads.
  def hearth_credit_buttons
    hearth_credit_buttons_for(current_user)
  end

  # Credit buttons belong to a household, not a person, so a hearth shows the same
  # ones to everyone in the house. Scoped by the hearth OWNER's household when
  # building a hearth's items (a shared hearth is the owner's), by the viewer's
  # when managing buttons — the same household in both cases, since a hearth is
  # only ever shared within one.
  def hearth_credit_buttons_for(user)
    return ChoreCreditButton.none if user.chore_household_id.nil?

    ChoreCreditButton.where(chore_household_id: user.chore_household_id)
  end

  # When a hearth press happened, as the hearth says (see HearthSync.pressed_at):
  # never in the future, and the server's clock when it didn't say.
  def hearth_press_time(raw)
    at = HearthSync.pressed_at(params, legacy: raw) || Time.current
    [at, Time.current].min
  end

  # Spell buttons a press may cast: your own, plus a household member's, so a
  # shared hearth's buttons work. The cast is still as the spell's owner; the
  # hearth's own view gate is what keeps a stranger from ever reaching here.
  def hearth_spell_buttons_scope
    return current_user.hearth_spell_buttons if current_user.chore_household_id.nil?

    HearthSpellButton.where(user_id: current_user.chore_household_user_ids)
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

  # The chores a hearth's pickers search (a button's chore, a pin): every active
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
  # The hearth's doer setting as its select spells it.
  def hearth_doer_value(convo)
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

  # Answers with the button as its list row AND as the circle the hearth draws,
  # so the hearth can put it in place without fetching itself again.
  def save_spell_button(button, status: :ok)
    attrs = params.require(:button).permit(:label, :icon, :color, :spell_id)
    spell = current_user.accessible_spells.find_by(id: attrs[:spell_id]) if attrs.key?(:spell_id)
    return render(json: { errors: ["Pick a spell"] }, status: :unprocessable_entity) if attrs.key?(:spell_id) && spell.nil?

    button.assign_attributes(attrs.except(:spell_id))
    button.spell = spell if spell
    button.tags = params[:button][:tags_csv].to_s.split(",").map(&:strip).compact_blank if params[:button].key?(:tags_csv)

    if button.save
      announce_hearth_change
      render json: { button: spell_button_wire(button), item: button.hearth_item }, status: status
    else
      render json: { errors: button.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # Other screens showing the hearth it was changed from fetch it again.
  # The hearth a list press came from and the item, when it's on the list that
  # hearth shows.
  def hearth_list_item
    convo = Conversation.accessible_hearths_for(current_user).find_by(id: params[:conversation_id])
    list = convo && Familiar::HearthList.list_for(convo)
    return [convo, nil] if list.nil?

    [convo, list.list_items.with_deleted.where(permanent: false).find_by(id: params[:id])]
  end

  # When a press made offline happened: the time it carries, however long the
  # queue held it, never in the future.
  def hearth_pressed_at(value)
    hearth_press_time(value)
  end

  def announce_hearth_change
    hearth = current_user.conversations.active.familiar.hearth.find_by(id: params[:conversation_id])
    broadcast_convo_change(hearth, :updated) if hearth
  end

  def spell_button_wire(button)
    {
      id:         button.id,
      label:      button.label,
      icon:       button.icon,
      color:      button.color,
      tags:       button.tags,
      spell_id:   button.spell_id,
      spell_name: button.spell&.name,
      monitor:    button.monitor_channel,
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

  # Which thread the page opens on, and the list beside it. `only_familiar`
  # narrows the whole page to Familiar threads; a non-owner is already pinned
  # there, and the kiosk pins itself there too.

  def load_thread(only_familiar: false, prefer: nil)
    familiar = only_familiar || familiar_only?
    # Hearths are their own surface (/hearth), never a chat-drawer row — the
    # hearth action loads its thread directly rather than through here.
    scope = current_user.conversations.active.not_hearth.ordered
    scope = scope.familiar if familiar
    @conversations = scope.to_a
    @conversation  = open_thread(prefer) || default_conversation(familiar)
    @messages      = @conversation.visible_messages.chronological.last(HISTORY_LIMIT)
  end

  # Which of the visible threads to open, most specific first: one the URL
  # named, then one this page was set to (the kiosk's pin), then whichever
  # spoke most recently.
  #
  # Resolved against @conversations throughout, so an archived thread, someone
  # else's, or a claude thread a familiar-only member asked for all fall through
  # rather than being honoured.
  def open_thread(preferred_id)
    requested_conversation ||
      @conversations.detect { |c| c.id == preferred_id } ||
      @conversations.first
  end

  def authorize_owner
    return if familiar_accessible?
    return if redirect_to_about_page

    head :forbidden
  end

  # See User#familiar_access?, which the hero's own controllers share.
  def familiar_accessible?
    current_user&.familiar_access?
  end

  # Non-owner household members get Familiar ONLY. claude/bash/speak modes
  # hand off to the owner's Mac, so they stay owner-exclusive; everyone
  # else is pinned to :familiar for both new conversations and dispatch.
  def familiar_only?
    !current_user&.me?
  end

  # Where a new thread should open. Only meaningful for the modes that have a
  # working directory at all — a Familiar thread has no shell and no filesystem, so
  # a cwd on one would be a value nothing reads.
  #
  # Rails is the source of truth only until the Mac has state of its own: the
  # Mac seeds from this on the first turn and owns it from then on, because
  # `!cd` has to keep working and a stale value here must never yank a session
  # out from under someone mid-conversation.
  CWD_MODES = %w[claude bash].freeze

  # A Mac thread can open on the other Mac than its mode would pick: a Claude
  # thread on the laptop, the way `cn` opens one there. Same move as `/machine`,
  # made before the thread has a session to lose.
  def requested_machine(mode)
    return {} if familiar_only? || CWD_MODES.exclude?(mode.to_s)

    machine = params[:machine].to_s.presence_in(Conversation.machines.keys)
    machine ? { machine: machine.to_sym } : {}
  end

  # Auto is the only mode a new thread can ask for; ask is what an unset one is.
  def starting_permission(mode)
    return {} unless mode.to_s == "claude" && params[:permission_mode].to_s == "auto"

    { "permission_mode" => "auto" }
  end

  def starting_cwd(mode)
    return {} unless CWD_MODES.include?(mode.to_s)

    path = params[:cwd].to_s.strip
    return {} if path.empty? || !MacWorkspaces.plausible?(path)

    { "cwd" => MacWorkspaces.tidy(path) }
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
  # normal claude default; familiar-only members and the kiosk get a Familiar thread,
  # since neither has any use for another kind.
  def default_conversation(only_familiar=familiar_only?)
    # Landing with nothing to open IS starting a new thread, and for somebody
    # who only has Familiar it is their first one - the place an introduction is
    # worth the most.
    if only_familiar
      convo = current_user.conversations.create!(mode: :familiar)
      Familiar::Intro.start!(convo)
      return convo
    end

    Conversation.default_for(current_user)
  end

  # The thread the URL asks for. The client keeps the open one in the query
  # string (see `rememberConversationInUrl`) so a reload comes back to what you
  # were reading. Without it #show falls back to "whichever thread has the
  # newest message" — a different thread any time a lookout fired somewhere else
  # while you were away, which then rendered the page in THAT pet's name,
  # avatar and favicon over the thread the client restored.
  #
  # Resolved against the visible list rather than by id, so an archived thread,
  # someone else's, or a claude thread a familiar-only member asked for all fall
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
      convo = current_user.conversations.find_by(id: id)
      return nil if convo.nil? && missing_ok
      return convo if convo
    end

    Conversation.default_for(current_user)
  end

  def normalized_mode(raw)
    sym = raw.to_s.downcase.to_sym
    Conversation.modes.key?(sym.to_s) ? sym : :claude
  end

  # Which companion a new Familiar thread wears. Empty when they didn't pick one
  # or it isn't a Familiar thread, which leaves Conversation's before_create
  # to seed the account's own default exactly as it always did. An unknown
  # theme is dropped for the same reason: falling back to their default beats
  # storing a string nothing in Familiar::Themes can render.
  def requested_theme(mode)
    return {} unless mode.to_sym == :familiar

    theme = params[:familiar_theme].to_s.downcase.to_sym
    return {} unless Familiar::Themes.keys.include?(theme)

    { familiar_theme: theme, theme_chosen: true }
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
        unread_total:    Conversation.unread_total_for(current_user),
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
    return "`#{arg}` doesn't look like a directory." unless MacWorkspaces.plausible?(arg)

    path = MacWorkspaces.tidy(arg)
    conversation.update!(metadata: conversation.metadata.to_h.merge("cwd" => path))
    broadcast_convo_change(conversation, :updated)

    reached = MacAgent.set_cwd(
      conversation_id: conversation.id,
      cwd:             path,
      machine:         conversation.machine,
    )
    known   = MacWorkspaces.all(conversation.machine).include?(path)
    machine = MacAgent.name_of(conversation.machine)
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
    usage   = "usage: `/machine mini|laptop` - this thread runs on #{MacAgent.name_of(current)}."
    return usage if arg.empty?

    target = arg.downcase.to_sym
    return usage unless Conversation.machines.key?(target.to_s)
    return "Already on #{MacAgent.name_of(target)}." if target == current
    return "#{conversation.mode.capitalize} threads don't run on a Mac." unless conversation.mac?

    MacAgent.reset_claude_session(conversation_id: conversation.id, machine: target)
    metadata = conversation.metadata.to_h.merge("claude_session_id" => nil, "claude_session_name" => nil)
    conversation.update!(machine: target, metadata: metadata)
    broadcast_convo_change(conversation, :updated)
    "Moved to #{MacAgent.name_of(target)}. The next turn starts a fresh Claude session there."
  end

  def machine_note(conversation)
    return "" unless conversation.mac? && conversation.saved_change_to_machine?

    " It runs on #{MacAgent.name_of(conversation.machine)}."
  end

  # The message they long-pressed to reply to, by id. The client sends it on its
  # own or inside `metadata`, as a descriptor of which only the id is taken.
  def reply_to_param(incoming_meta=nil)
    incoming_meta ||= ((params[:metadata] || {}).to_unsafe_h rescue {})
    reply_to = params[:reply_to].presence || incoming_meta.to_h.symbolize_keys[:reply_to]
    reply_to.is_a?(Hash) ? reply_to["id"] : reply_to
  end

  def current_cwd(conversation)
    "`#{conversation.metadata.to_h["cwd"].presence || MacWorkspaces::DEFAULT}`"
  end

  # Slash commands whose scope is the conversation record itself.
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
      return ack(conversation, "Familiar threads have no working directory.") if familiar_only?

      return ack(conversation, handle_cd(conversation, arg))
    when "mode"
      return ack(conversation, "Familiar is the only mode available to you.") if familiar_only?

      new_mode = normalized_mode(arg)
      return ack(conversation, "usage: `/mode claude|bash|speak|familiar`") if arg.empty?

      conversation.update!(mode: new_mode)
      broadcast_convo_change(conversation, :updated)
      ack(conversation, "Mode set to **#{new_mode}** for this conversation.#{machine_note(conversation)}")
    when "machine"
      return ack(conversation, "Familiar threads don't run on a Mac.") if familiar_only?

      ack(conversation, move_machine(conversation, arg))
    when "j", "speak"
      # Not ours to answer: MessageIntake routes the words to Incantation, the
      # same way it does for the Mac CLI, which never comes through here. Only
      # the empty one stops, because there is nothing to say.
      return ack(conversation, "Incantation is the owner's.") if familiar_only?
      return ack(conversation, "usage: `/j COMMAND`") if arg.empty?

      nil
    when "feature"
      # Claude on the Mini builds it and opens a PR (FeatureBuilder). It runs
      # in the owner's checkout, so it's the owner's.
      return ack(conversation, "Feature builds are the owner's.") if familiar_only?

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
      return ack(conversation, "Audits are the owner's.") if familiar_only?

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
      return ack(conversation, "Quick sessions are the owner's.") if familiar_only?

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
      # Listening to a call on the Mac by hand (Familiar::CallAsk): the question
      # itself when no style is given, else a line saying what's starting.
      kind, said = Familiar::CallAsk.slash!(user: current_user, conversation: conversation, arg: arg)
      kind == :message ? said : ack(conversation, said)
    when "familiar"
      switch_familiar_theme(conversation, arg)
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
  # The scheduled one is a recurring reminder (Familiar::TodaySchedule) and the
  # hero chip that used to run one by hand is long gone, which left asking for
  # a briefing dependent on the model choosing to reach for the `today_briefing`
  # talent — and that talent's own description tells it that almost nothing said to
  # it is a reason to. A typed command is the deterministic way back in.
  #
  # `scheduled: false` skips the sleep guard on purpose, matching the comment on
  # Familiar::TodayBriefing.deliver!: somebody typing this at 2am has already
  # answered the question the guard exists to ask.
  #
  # Returns the SEED, not an acknowledgement, and that is the whole trick.
  #
  # Every other slash command acks because it has something to report. This one
  # doesn't: the briefing is the answer, and it opens with a greeting its prompt
  # works harder on than anything else. A line above saying it's on its way is
  # the receipt the `today_briefing` talent already refuses for the same reason —
  # "a 'Called Today ✓' pill over a message that opens with a greeting is the
  # chip saying what the next line is about to say".
  #
  # The seed is a real persisted message, so the caller has something to render,
  # and it carries `hidden: true`, which the client drops on sight (see
  # familiar/index.js). So nothing appears until the briefing itself does.
  def send_today_briefing(conversation)
    unless conversation.familiar?
      return ack(conversation, "`/today` is a Familiar thing - this conversation is in #{conversation.mode} mode.")
    end

    Familiar::TodayBriefing.deliver!(conversation.user, conversation, scheduled: false)
  end

  # Swap which pet this Familiar thread wears, mid-conversation. The theme lives on
  # the row, so the next turn's persona, voice profile, and face vocabulary all
  # follow automatically. The stored expression is reset to `neutral` because a
  # mood from the old pet (e.g. Moss's `wink`) has no art in the new one and
  # would render blank.
  def switch_familiar_theme(conversation, arg)
    return ack(conversation, "`/familiar` is a Familiar thing - this conversation is in #{conversation.mode} mode.") unless conversation.familiar?

    theme  = arg.downcase
    themes = Familiar::Themes.keys.map(&:to_s)
    return ack(conversation, "usage: `/familiar #{themes.join("|")}`") unless themes.include?(theme)

    name = Familiar::Themes.name_for(theme)
    return ack(conversation, "This thread is already **#{name}**!") if conversation.familiar_theme.to_s == theme

    conversation.update!(familiar_theme: theme, familiar_expression: "neutral")
    broadcast_convo_change(conversation, :updated)
    ack(conversation, "This thread is **#{name}** now. Say hi!")
  end

  # Drop a RESET POINT in the thread: everything above it stops being sent as
  # history, and everything from here on is the whole conversation as far as the
  # model is concerned. `/compact`, `/forget`, and `/reset` are the same thing.
  #
  # `familiar_recap_at` is the line Familiar::Oracle::History truncates at, so moving it
  # to now means the next turn opens on an empty transcript. Nothing is deleted:
  # the messages stay on screen and scrollable, and lore, this thread's
  # notes, stashed ideas, chores, reminders, and lookouts are all separate records
  # that never went through history in the first place. It's a fresh start
  # without losing the thread you were in.
  #
  # Distinct from Familiar::Compactor, which summarizes the stretch first and hands
  # the recap forward. This is the version you reach for when the history itself
  # is the problem — Familiar answering from the shape of the last few turns rather
  # than from the request in front of it — so the recap is cleared, not written.
  def compact_conversation(conversation)
    return ack(conversation, "`/reset` is a Familiar thing - this conversation is in #{conversation.mode} mode.") unless conversation.familiar?

    # The day lines are the app's, not turns.
    history = Familiar::Oracle::History.build(conversation, upto: nil)
    dropped = history.count { |item| item[:role] != :developer }
    metadata = (conversation.metadata || {}).merge(
      "familiar_recap"    => nil,
      "familiar_recap_at" => Time.current.iso8601(6),
    ).compact
    conversation.update!(metadata: metadata)
    # The topic line goes with it. This command exists for "Familiar answering from
    # the shape of the last few turns rather than from the request in front of
    # it", and the topic is that shape in one sentence, sitting in the prompt
    # under a heading that says it is what's happening right now. Clearing the
    # history and leaving it behind removes the transcript and keeps the
    # summary of it, which is the half that was doing the steering.
    Familiar::TopicState.clear!(conversation)

    # Worded as the APP reporting, not the companion talking. A slash ack is a
    # `kind: :system` message that happens to sit in the same bubble the pet
    # uses, and "Fresh start from here" read as Byte's voice in a Suki thread —
    # which is nobody's, since Suki didn't say it and Byte isn't in the room.
    # Naming the companion instead of speaking as one settles whose history it
    # is without putting words in anybody's mouth.
    ack(
      conversation,
      "History cleared. The last #{dropped} #{"turn".pluralize(dropped)} won't be sent to " \
      "**#{conversation.familiar_name}** any more — everything above is still on screen, and " \
      "lore, notes, reminders, and lookouts are untouched.",
    )
  end

  def fork_conversation(source, custom_name)
    cwd = source.metadata.is_a?(Hash) ? source.metadata["cwd"] : nil
    new_name = custom_name.presence || "#{source.display_name} (continued)"

    forked = current_user.conversations.create!(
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
    message = conversation.messages.create!(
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
