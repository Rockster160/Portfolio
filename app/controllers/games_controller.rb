class GamesController < ApplicationController
  before_action :authorize_user
  # Games themes itself from the phone's own light/dark setting. The site's
  # html.dark-mode class drags in `.dark-mode button:hover` (0,2,1), which
  # outranks every games button rule and leaves a tapped key painted blue.
  before_action { @skip_dark_mode = true }
  before_action :set_play, only: [:edit_finish, :finish, :abandon, :destroy_play]
  before_action :set_household_play, only: [:show, :replay]
  before_action :set_template, only: [
    :edit_template,
    :show_setup,
    :update_template,
    :destroy_template,
    :update_setup,
    :upload_setup_image,
  ]

  # GET /games - `q` narrows the games to the ones whose name, alias or tags
  # hold every word of it.
  def index
    @active_play = current_user.game_plays.active.order(started_at: :desc).first
    @history = history_rows
    @query = params[:q].to_s.squish
    @tiles = template_tiles(@history)
    @tiles = @tiles.select { |tile| tile[:template].matches?(@query) } if @query.present?
    render :index
  end

  # GET /games/plays/:id - a live play (own screen, driven by JS + the
  # offline queue) or a finished/abandoned one (plain read-only stats page).
  # One URL, real and bookmarkable either way - which is the whole point.
  def show
    if @play.active?
      @play_bootstrap = serialize_play(@play)
      render :play
    else
      @stats = GamePlay::Stats.for_play(@play)
      render :show
    end
  end

  # POST /games/plays/:id/replay - same template, settings and players as
  # @play, first player rotated by one, opening on the setup screen like any
  # new game, since the table has to be set out again too. No form: asking
  # for players again is Setup's job (a template picked fresh), not a
  # specific past play's.
  def replay
    new_play = current_user.game_plays.create!(
      game_template_id: @play.game_template_id,
      client_uuid:      SecureRandom.uuid,
      name:             @play.name,
      settings:         @play.settings,
      players:          @play.players.rotate,
      dice_mode:        @play.dice_mode,
      setup_started_at: Time.current,
      status:           :active,
    )
    new_play.ensure_action_event!
    redirect_to game_play_path(new_play.id)
  end

  # GET /games/new
  def new
    @templates = library.by_last_played.to_a
    # Who sat down for each game last time, at anybody's table in the
    # household, oldest first so the latest wins.
    plays = household_plays.where.not(game_template_id: nil).order(:created_at)
    @last_players = plays.pluck(:game_template_id, :players).to_h
    render :new
  end

  # GET /games/plays/:id/finish - the end-of-game form. A real page, a real
  # <form>, posts to #finish below and redirects back to #show on success.
  # A finished play opens with the scores saved on it, which may have been
  # corrected by hand; otherwise they're the points added during play.
  def edit_finish
    @scores = @play.final_scores if @play.finished?
    @scores ||= @play.game_score_entries.live.group(:player_name).sum(:delta)
    @stats = GamePlay::Stats.for_play(@play)
    render :finish
  end

  # POST /games/plays/:client_uuid/finish
  def finish
    @play.finish!(
      final_scores:     numeric_scores(finish_params[:final_scores]),
      started_at:       parse_iso(finish_params[:started_at]) || @play.started_at,
      ended_at:         parse_iso(finish_params[:ended_at]) || Time.current,
      duration_minutes: finish_params[:duration_minutes].presence&.to_i,
    )
    respond_to do |format|
      format.html { redirect_to game_play_path(@play.id) }
      format.json { render json: serialize_play(@play).merge(stats: GamePlay::Stats.for_play(@play)) }
    end
  end

  # POST /games/plays/:client_uuid/abandon - one dropped before its first turn
  # is deleted outright rather than kept as abandoned.
  def abandon
    @play.abandon!
    respond_to do |format|
      format.html { redirect_to games_path }
      format.json { @play.destroyed? ? head(:no_content) : render(json: serialize_play(@play)) }
    end
  end

  # DELETE /games/plays/:id - only whoever recorded it.
  def destroy_play
    @play.discard!
    redirect_to games_path
  end

  # GET /g/:key - the short link a game's QR label points at, stuck on its box.
  # A game of it already going opens where it was left; otherwise New Game
  # opens with it picked.
  def scan
    template = library.from_key(params[:key])
    play = current_user.game_plays.active.where(game_template_id: template.id)
    play = play.order(created_at: :desc).first
    return redirect_to(game_play_path(play.id)) if play

    redirect_to new_game_path(template_id: template.id)
  end

  # GET /games/legacy/:id - a manually-logged Game ActionEvent that never
  # got linked to a play (new manual logging keeps working this way; see
  # Spell 283). Everything backfilled now lives at #show instead.
  def legacy_show
    @event = household_game_events.find(params[:id])
  end

  # GET /games/player_colors -> { "chelsea" => "#d6609a", ... }
  #
  # One query over every household play's `players` jsonb, since the same
  # people sit at each phone's table. The most RECENT play with a given name
  # wins, so a changed colour propagates forward without rewriting history.
  # Cached client-side so it works offline.
  def player_colors
    colors = {}
    household_plays.order(created_at: :asc).pluck(:players).each do |players|
      Array(players).each do |p|
        name = p["name"].to_s.strip.downcase
        colors[name] = p["color"] if name.present? && p["color"].present?
      end
    end
    render json: colors
  end

  # POST /games/templates - create or save-to-template from New Game
  def upsert_template
    template = params[:id].presence ? library.find(params[:id]) : current_user.game_templates.build
    template.assign_attributes(template_params)
    template.save!
    render json: serialize_template(template), status: (template.previously_new_record? ? :created : :ok)
  end

  # GET /games/templates/:id - one game: its settings (editable), how it's
  # gone over time, and every play of it including hand-logged ones.
  def edit_template
    load_template_page
    render :edit_template
  end

  # GET /games/templates/:id/setup - the game's setup and player-order notes
  # as a play would show them, read without starting one. Notes that change
  # with the player count open at the count of the game's last play.
  def show_setup
    counts = GameNotes::PLAYER_COUNTS
    last = household_plays.where(game_template_id: @template.id).order(:created_at).last
    seated = params[:players].presence || Array(last&.players).size.nonzero? || 2
    @players = seated.to_i.clamp(counts.min, counts.max)
    @dynamic = GameNotes.dynamic?(@template.setup_notes) || GameNotes.dynamic?(@template.order_notes)
    render :setup
  end

  # PATCH /games/templates/:id
  def update_template
    if @template.update(template_form_params)
      redirect_to game_template_path(@template, saved: 1)
    else
      load_template_page
      render :edit_template, status: :unprocessable_entity
    end
  end

  # DELETE /games/templates/:id - the plays stay (they carry their own name
  # and settings snapshot); only the saved setup goes. Only whoever saved it
  # can take it out of the household's library.
  def destroy_template
    return head(:forbidden) unless @template.user_id == current_user.id

    @template.destroy!
    redirect_to games_path
  end

  # PATCH /games/templates/:id/setup - the setup or player-order notes, edited
  # from the setup screen. Only the ones sent change. Hands back both rendered,
  # to draw in place.
  def update_setup
    notes = params.permit(:setup_notes, :order_notes).to_h
    @template.update!(notes.transform_values { |text| text.to_s.strip.presence })
    render json: @template.rendered_notes
  end

  # POST /games/templates/:id/setup_images - one photo, answered with the
  # markdown that shows it. The link is the short path below rather than the
  # blob's own signed URL, so the line stays readable while editing around it.
  def upload_setup_image
    file = params.require(:file)
    return head(:unprocessable_entity) unless file.content_type.to_s.start_with?("image/")

    blob = ActiveStorage::Blob.create_and_upload!(
      io:           file,
      filename:     file.original_filename.to_s,
      content_type: file.content_type,
    )
    @template.setup_images.attach(blob)
    attachment = @template.setup_images_attachments.find_by!(blob: blob)
    render json: { markdown: "![Photo](#{game_setup_image_path(attachment.id)})" }
  end

  # GET /games/setup_images/:id - a setup photo, wherever the notes link it.
  def setup_image
    attachment = ActiveStorage::Attachment.find_by!(
      id:          params[:id],
      name:        :setup_images,
      record_type: GameTemplate.name,
      record_id:   library.select(:id),
    )
    redirect_to rails_blob_path(attachment.blob, only_path: true)
  end

  private

  def library
    GameTemplate.shared_with(current_user)
  end

  def household_plays
    GamePlay.where(user_id: current_user.chore_household_user_ids)
  end

  def household_game_events
    ActionEvent.where(user_id: current_user.chore_household_user_ids, name: "Game")
  end

  def set_template
    @template = library.find(params[:id])
  end

  def load_template_page
    @history = history_rows.select { |row| template_row?(@template, row) }
    @all_time = GamePlay::Stats.for_template(@template, household_plays)
  end

  def template_row?(template, row)
    names = [template.name_was || template.name, *Array(template.aliases_was || template.aliases)]
    names = names.map { |n| n.to_s.strip.downcase }
    row[:template_id] == template.id || names.include?(row[:name].to_s.strip.downcase)
  end

  # The edit form sends dice as a choice plus an "other" box, and the list
  # fields as typed text ("1, 2, 5"; one alias per line or comma). The notes
  # save as they're typed, so they change here only when a form sends them.
  def template_form_params
    raw = params.require(:game_template).permit(
      :name,
      :dice_choice,
      :dice_other,
      :scoring,
      :win,
      :auto_advance,
      :score_presets,
      :aliases,
      :phases,
      :first_player,
      :setup_notes,
      :order_notes,
      :tags,
    )
    dice = raw[:dice_choice] == "other" ? raw[:dice_other] : raw[:dice_choice]
    name = raw[:name].to_s.strip
    attributes = {
      name:          name,
      dice:          dice.to_s.strip.downcase.presence,
      scoring:       raw[:scoring],
      win:           raw[:win],
      auto_advance:  raw[:auto_advance] == "1",
      score_presets: GameTemplate.parse_score_presets(raw[:score_presets]),
      aliases:       raw[:aliases].to_s.split(/[,\n]/).map(&:strip).compact_blank.uniq.reject { |a| a.casecmp?(name) },
      phases:        GameTemplate.parse_phases(raw[:phases]),
      first_player:  raw[:first_player].presence || :keep,
      tags:          GameTemplate.parse_tags(raw[:tags]),
    }
    [:setup_notes, :order_notes].each do |field|
      attributes[field] = raw[field].to_s.strip.presence if raw.key?(field)
    end
    attributes
  end

  # One feed: finished/abandoned plays from this app, plus any legacy `Game`
  # ActionEvent that was never linked to a play (manual logging that happens
  # outside the app keeps working, per Spell 283).
  def history_rows
    played = household_plays.where(status: [:finished, :abandoned]).map { |p|
      {
        source:           "play",
        id:               p.id,
        template_id:      p.game_template_id,
        name:             p.name,
        colors:           Array(p.players).to_h { |pl| [pl["name"], pl["color"]] },
        date:             (p.started_at || p.created_at).iso8601(3),
        duration_minutes: p.duration,
        winner_names:     p.winner_names,
        final_scores:     p.final_scores,
        abandoned:        p.abandoned?,
      }
    }
    legacy = household_game_events.reject { |e| e.data.to_h["play_id"].present? }.map { |e|
      data = e.data.to_h
      {
        source:           "legacy",
        id:               e.id,
        template_id:      nil,
        name:             e.notes,
        colors:           {},
        date:             e.timestamp.iso8601(3),
        duration_minutes: data["duration"].presence&.to_i,
        winner_names:     [],
        final_scores:     data["players"] || {},
        abandoned:        !!data["abandoned"],
      }
    }
    (played + legacy).sort_by { |r| r[:date] }.reverse
  end

  def set_play
    @play = find_play!(params[:id] || params[:client_uuid])
  end

  # A play anyone in the household has finished can be read and played again.
  # One still going belongs to the phone recording it: its offline queue is
  # the only copy of the latest turns, so a second phone can't drive it too.
  def set_household_play
    @play = find_play!(params[:id])
  rescue ActiveRecord::RecordNotFound
    raise unless params[:id].to_s.match?(/\A\d+\z/)

    @play = household_plays.where.not(status: :active).find(params[:id])
  end

  def find_play!(token)
    by_uuid = current_user.game_plays.find_by(client_uuid: token) if token.to_s.include?("-")
    by_uuid || current_user.game_plays.find(token)
  end

  # The form posts every score as a string. Compared as strings, "55" beats
  # "130" and the wrong person wins; a blank box is "no score", not 0.
  def numeric_scores(raw)
    raw.to_h.transform_values { |v| v.to_s.strip.match?(/\A-?\d+\z/) ? v.to_i : nil }
  end

  # Every saved game, most recently played first, with how often it's been
  # played - counting manually logged events filed under its name or an alias.
  def template_tiles(history)
    library.by_last_played.map { |t|
      rows = history.select { |r| template_row?(t, r) }
      { template: t, plays: rows.size, last_played: rows.map { |r| r[:date] }.max }
    }.sort_by { |tile| tile[:last_played].to_s }.reverse
  end

  def finish_params
    params.permit(:started_at, :ended_at, :duration_minutes, final_scores: {}).to_h.symbolize_keys
  end

  def template_params
    params.permit(:name, :dice, :scoring, :win, :auto_advance, score_presets: [], aliases: [])
  end

  # current_user.parse_time, not a bare Time.zone.parse - the finish form's
  # `started_at` is a zoneless datetime-local string, and parsing that
  # against the wrong zone silently shifts it by hours.
  def parse_iso(str)
    return nil if str.blank?

    current_user.parse_time(str)
  rescue ArgumentError
    nil
  end

  def serialize_template(t)
    {
      id:             t.id,
      name:           t.name,
      dice:           t.dice,
      scoring:        t.scoring,
      win:            t.win,
      auto_advance:   t.auto_advance,
      score_presets:  t.score_presets,
      aliases:        t.aliases,
      phases:         t.phases,
      first_player:   t.first_player,
      last_played_at: t.game_plays.maximum(:started_at)&.iso8601(3),
    }
  end

  def serialize_play(play)
    {
      id:                    play.id,
      client_uuid:           play.client_uuid,
      name:                  play.name,
      game_template_id:      play.game_template_id,
      settings:              play.settings,
      players:               play.players,
      started_at:            play.started_at&.iso8601(3),
      ended_at:              play.ended_at&.iso8601(3),
      duration_minutes:      play.duration,
      dice_mode:             play.dice_mode,
      status:                play.status,
      current_player_index:  play.current_player_index,
      phase_state:           play.phase_state,
      setup_started_at:      play.setup_started_at&.iso8601(3),
      setup_notes:           play.game_template&.setup_notes,
      setup_html:            play.game_template&.setup_html(players: Array(play.players).size),
      setup_html_by_players: play.game_template&.setup_html_by_players,
      order_notes:           play.game_template&.order_notes,
      order_html:            play.game_template&.order_html(players: Array(play.players).size),
      order_html_by_players: play.game_template&.order_html_by_players,
      final_scores:          play.final_scores,
      winner_names:          play.winner_names,
      action_event_id:       play.action_event_id,
      rolls:                 play.game_rolls.live.ordered.map { |r| serialize_roll(r) },
      scores:                play.game_score_entries.live.ordered.map { |s| serialize_score(s) },
    }
  end

  def serialize_roll(r)
    {
      client_uuid:  r.client_uuid,
      player_name:  r.player_name,
      player_index: r.player_index,
      value:        r.value,
      dice:         r.dice,
      faces:        r.faces,
      source:       r.source,
      rolled_at:    r.rolled_at.iso8601(3),
    }
  end

  def serialize_score(s)
    {
      client_uuid: s.client_uuid,
      player_name: s.player_name,
      delta:       s.delta,
      entered_at:  s.entered_at.iso8601(3),
    }
  end
end
