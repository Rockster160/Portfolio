require "rails_helper"

RSpec.describe GamesController do
  let(:user) { create(:user) }

  before { sign_in(user) }

  def build_play(**attrs)
    user.game_plays.create!({
      name:        "Catan",
      client_uuid: SecureRandom.uuid,
      started_at:  1.hour.ago,
      players:     [{ "name" => "Rocco" }, { "name" => "Chelsea" }],
      settings:    { "scoring" => "individual" },
    }.merge(attrs))
  end

  describe "GET /games" do
    it "succeeds with templates, an active play, and a legacy Game event with no data at all" do
      template = user.game_templates.create!(name: "Catan")
      build_play(game_template_id: template.id)
      user.action_events.create!(name: "Game", notes: "Risk", timestamp: 1.year.ago, data: nil)

      get games_path
      expect(response).to have_http_status(:success)
    end

    it "narrows the games to the ones whose name, alias or tags hold every word searched" do
      user.game_templates.create!(name: "Wingspan", tags: ["chill", "engine building"])
      user.game_templates.create!(name: "Codenames", aliases: ["Spy words"], tags: ["party"])
      user.game_templates.create!(name: "Twilight Imperium", tags: ["competitive"])
      tile_names = -> {
        Nokogiri::HTML(response.body).css(".games-tile-name").map { |name| name.text.strip }
      }

      get games_path(q: "chill")
      expect(tile_names.call).to eq(["Wingspan"])

      get games_path(q: "spy party")
      expect(tile_names.call).to eq(["Codenames"])

      get games_path(q: "chill party")
      expect(tile_names.call).to be_empty
      expect(response.body).to include("No games match.")
    end
  end

  describe "GET /games/plays/:id" do
    it "renders the live play page for an active play, bootstrap included" do
      play = build_play
      get game_play_path(play.id)

      expect(response).to have_http_status(:success)
      expect(response.body).to include("play-bootstrap")
      expect(response.body).to include(play.client_uuid)
    end

    it "renders the read-only stats page for a finished play, linking to edit and replay" do
      play = build_play(status: :finished, winner_names: ["Rocco"], final_scores: { "Rocco" => 55 })

      get game_play_path(play.id)

      expect(response).to have_http_status(:success)
      expect(response.body).to include("Rocco")
      expect(response.body).to include(edit_finish_game_play_path(play.id), replay_game_play_path(play.id))
    end
  end

  describe "POST /games/plays/:id/replay" do
    it "starts a new play with the same players, rotated, on the setup screen" do
      template = user.game_templates.create!(name: "Catan")
      play = build_play(
        status:           :finished,
        game_template_id: template.id,
        players:          [{ "name" => "Rocco" }, { "name" => "Chelsea" }],
      )

      expect { post replay_game_play_path(play.id) }.to change { user.game_plays.active.count }.by(1)

      new_play = user.game_plays.active.last
      expect(new_play.players.pluck("name")).to eq(["Chelsea", "Rocco"])
      expect(new_play.settings).to eq(play.settings)
      expect(new_play).to be_in_setup
      expect(new_play.started_at).to be_nil
      expect(response).to redirect_to(game_play_path(new_play.id))
    end
  end

  describe "setup notes" do
    let(:template) { user.game_templates.create!(name: "Slime Colony") }

    it "renders the notes onto a play still being set up" do
      template.update!(setup_notes: "## Each player\n- 3 slimes")
      play = build_play(game_template_id: template.id, started_at: nil, setup_started_at: 2.minutes.ago)

      get game_play_path(play.id)

      bootstrap = JSON.parse(Nokogiri::HTML(response.body).at_css("#play-bootstrap").text)
      expect(bootstrap["setup_html"]).to include("<h2>Each player</h2>")
    end

    it "draws notes that change with the player count for every count, the table's own count first" do
      template.update!(setup_notes: "Draw {{ players > 2 ? 5 : 4 }} cards")
      play = build_play(game_template_id: template.id, started_at: nil, setup_started_at: 2.minutes.ago)

      get game_play_path(play.id)

      bootstrap = JSON.parse(Nokogiri::HTML(response.body).at_css("#play-bootstrap").text)
      expect(bootstrap["setup_html"]).to include("Draw 4 cards")
      expect(bootstrap["setup_html_by_players"]["2"]).to include("Draw 4 cards")
      expect(bootstrap["setup_html_by_players"]["3"]).to include("Draw 5 cards")
      expect(bootstrap["order_html_by_players"]).to be_nil
    end

    it "hands back every count's notes when they're edited to depend on it" do
      patch game_template_setup_path(template), params: { setup_notes: "{% if players == 2 %}Two{% endif %}" }, as: :json

      expect(response.parsed_body["setup_html_by_players"]["2"]).to include("Two")
      expect(response.parsed_body["setup_html_by_players"]["3"]).not_to include("Two")
    end

    it "saves notes edited mid-game and hands back the rendered page" do
      patch game_template_setup_path(template), params: { setup_notes: "**Ten** slimes" }, as: :json

      expect(template.reload.setup_notes).to eq("**Ten** slimes")
      expect(response.parsed_body["setup_html"]).to include("<strong>Ten</strong>")
    end

    it "renders the player order notes onto the play too" do
      template.update!(order_notes: "*Youngest* goes first")
      play = build_play(game_template_id: template.id, started_at: nil, setup_started_at: 2.minutes.ago)

      get game_play_path(play.id)

      bootstrap = JSON.parse(Nokogiri::HTML(response.body).at_css("#play-bootstrap").text)
      expect(bootstrap["order_notes"]).to eq("*Youngest* goes first")
      expect(bootstrap["order_html"]).to include("<strong>Youngest</strong>")
    end

    it "saves only the notes it was sent, leaving the other kind alone" do
      template.update!(setup_notes: "Ten slimes", order_notes: "Youngest first")

      patch game_template_setup_path(template), params: { order_notes: "Oldest first" }, as: :json

      template.reload
      expect(template.order_notes).to eq("Oldest first")
      expect(template.setup_notes).to eq("Ten slimes")
      expect(response.parsed_body["order_html"]).to include("Oldest first")

      patch game_template_setup_path(template), params: { order_notes: " " }, as: :json
      expect(template.reload.order_notes).to be_nil
      expect(template.setup_notes).to eq("Ten slimes")
    end

    it "stores a photo on the game and answers with a short markdown link that shows it" do
      file = Rack::Test::UploadedFile.new(StringIO.new("fake png"), "image/png", original_filename: "IMG (1).PNG")

      post game_template_setup_images_path(template), params: { file: file }

      attachment = template.reload.setup_images.sole
      expect(response.parsed_body["markdown"]).to eq("![Photo](#{game_setup_image_path(attachment.id)})")

      get game_setup_image_path(attachment.id)
      expect(response).to redirect_to(rails_blob_path(attachment.blob, only_path: true))
    end

    it "never shows another user's setup photo" do
      other = create(:user).game_templates.create!(name: "Theirs")
      other.setup_images.attach(io: StringIO.new("png"), filename: "theirs.png", content_type: "image/png")

      attachment = other.setup_images.sole
      get game_setup_image_path(attachment.id)

      expect(response).not_to redirect_to(rails_blob_path(attachment.blob, only_path: true))
    end

    it "refuses a file that isn't an image" do
      file = Rack::Test::UploadedFile.new(StringIO.new("%PDF"), "application/pdf", original_filename: "rules.pdf")

      post game_template_setup_images_path(template), params: { file: file }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(template.reload.setup_images.count).to eq(0)
    end
  end

  describe "GET /games/templates/:id/setup" do
    let(:template) { user.game_templates.create!(name: "Slime Colony") }

    it "shows the setup and player order as drawn, without starting a game" do
      template.update!(setup_notes: "## Each player\n- 3 slimes", order_notes: "Youngest goes first")

      expect { get game_template_setup_path(template) }.not_to change(GamePlay, :count)

      expect(response).to have_http_status(:success)
      expect(response.body).to include("<h2>Each player</h2>", "Youngest goes first")
    end

    it "draws notes that change with the player count for the count picked, else the last play's" do
      template.update!(setup_notes: "Draw {{ players > 2 ? 5 : 4 }} cards")
      build_play(game_template_id: template.id, players: [{ "name" => "A" }, { "name" => "B" }, { "name" => "C" }])

      get game_template_setup_path(template)
      expect(response.body).to include("Draw 5 cards")

      get game_template_setup_path(template, players: 2)
      expect(response.body).to include("Draw 4 cards")
      expect(response.body).not_to include("Draw 5 cards")
    end

    it "says so when there are no notes yet" do
      get game_template_setup_path(template)

      expect(response.body).to include("No setup notes yet.")
    end

    it "is linked from New game for a game with notes" do
      template.update!(setup_notes: "Ten slimes")
      user.game_templates.create!(name: "Risk")

      get new_game_path

      templates = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-games-templates-json]").text)
      expect(templates.to_h { |t| [t["name"], t["setup"]] }).to eq("Slime Colony" => true, "Risk" => false)
    end

    it "hands New game each game's setup notes drawn for every player count, to show under its rules" do
      template.update!(setup_notes: "Deal **{{ players > 2 ? 5 : 4 }}** slimes")
      user.game_templates.create!(name: "Risk", order_notes: "Youngest starts")

      get new_game_path

      templates = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-games-templates-json]").text)
      notes = templates.to_h { |t| [t["name"], t["notes"]] }
      expect(notes["Risk"]).to be_nil
      expect(notes["Slime Colony"]["setup_html_by_players"].values_at("2", "3")).to match([
        a_string_including("<strong>4</strong>"),
        a_string_including("<strong>5</strong>"),
      ])
    end

    it "does not show another user's game" do
      other = create(:user).game_templates.create!(name: "Risk", setup_notes: "Their secret setup")

      get game_template_setup_path(other)

      expect(response).not_to have_http_status(:success)
      expect(response.body).not_to include("Their secret setup")
    end
  end

  describe "GET /games/plays/:id/finish" do
    it "prefills current score totals" do
      play = build_play
      play.game_score_entries.create!(player_name: "Rocco", delta: 5, entered_at: Time.current, client_uuid: SecureRandom.uuid)
      play.game_score_entries.create!(player_name: "Rocco", delta: 3, entered_at: Time.current, client_uuid: SecureRandom.uuid)

      get edit_finish_game_play_path(play.id)

      expect(response).to have_http_status(:success)
      expect(response.body).to include('value="8"')
    end

    it "falls back to the play's saved final_scores when there are no live score entries (a backfilled play)" do
      play = build_play(status: :finished, final_scores: { "Rocco" => 130, "Chelsea" => 140 }, started_at: 3.months.ago)

      get edit_finish_game_play_path(play.id)

      expect(response.body).to include('value="130"')
      expect(response.body).to include('value="140"')
    end

    it "opens a finished play with the scores saved on it, not the points added during play", :aggregate_failures do
      play = build_play(status: :finished, final_scores: { "Rocco" => 39 })
      play.game_score_entries.create!(player_name: "Rocco", delta: 31, entered_at: Time.current, client_uuid: SecureRandom.uuid)

      get edit_finish_game_play_path(play.id)

      expect(response.body).to include('value="39"')
      expect(response.body).not_to include('value="31"')
    end

    # The winner is computed from the scores, never picked by hand.
    it "offers no winner control and never computes duration against Time.current for a finished play" do
      play = build_play(status: :finished, winner_names: ["Chelsea"], started_at: 3.months.ago, duration_minutes: nil)

      get edit_finish_game_play_path(play.id)

      expect(response.body).not_to include('name="winner_names')
      expect(response.body).not_to match(/name="duration_minutes" value="\d{4,}"/)
    end
  end

  describe "POST /games/plays/:client_uuid/finish" do
    it "finalizes the play and computes the winner from the submitted scores (json)" do
      play = build_play(settings: { "scoring" => "individual", "win" => "high" })
      play.ensure_action_event!

      post finish_game_play_path(play.client_uuid), params: {
        final_scores:     { "Rocco" => 55, "Chelsea" => 42 },
        ended_at:         Time.current.iso8601,
        duration_minutes: 45,
      }, as: :json

      expect(response).to have_http_status(:success)
      expect(play.reload.status).to eq("finished")
      expect(response.parsed_body["winner_names"]).to eq(["Rocco"])
      expect(response.parsed_body["stats"]).to be_present
    end

    it "compares the form's string scores as numbers, so 130 beats 55" do
      play = build_play(settings: { "scoring" => "individual", "win" => "high" })
      play.ensure_action_event!

      post finish_game_play_path(play.client_uuid), params: {
        final_scores: { "Rocco" => "55", "Chelsea" => "130" },
        ended_at:     Time.current.iso8601,
      }

      play.reload
      expect(play.winner_names).to eq(["Chelsea"])
      expect(play.final_scores).to eq({ "Rocco" => 55, "Chelsea" => 130 })
    end

    it "keeps a blank score box as no score rather than zero" do
      play = build_play(settings: { "scoring" => "individual", "win" => "low" })
      play.ensure_action_event!

      post finish_game_play_path(play.client_uuid), params: {
        final_scores: { "Rocco" => "12", "Chelsea" => "" },
        ended_at:     Time.current.iso8601,
      }

      play.reload
      expect(play.final_scores).to eq({ "Rocco" => 12, "Chelsea" => nil })
      expect(play.winner_names).to eq(["Rocco"])
    end

    it "redirects to the show page on a real form submission" do
      play = build_play
      play.ensure_action_event!

      post finish_game_play_path(play.client_uuid), params: {
        final_scores: { "Rocco" => 55, "Chelsea" => 42 },
      }

      expect(response).to redirect_to(game_play_path(play.id))
      expect(play.reload.status).to eq("finished")
    end
  end

  describe "POST /games/plays/:client_uuid/abandon" do
    it "marks the play abandoned and redirects to the index on a real form submission" do
      play = build_play
      play.ensure_action_event!

      post abandon_game_play_path(play.client_uuid)

      expect(play.reload.status).to eq("abandoned")
      expect(response).to redirect_to(games_path)
    end

    it "deletes a play still being set up, and its Game event, rather than keeping it" do
      play = build_play(started_at: nil, setup_started_at: 5.minutes.ago)
      event = play.ensure_action_event!

      post abandon_game_play_path(play.client_uuid)

      expect(GamePlay.exists?(play.id)).to be(false)
      expect(ActionEvent.exists?(event.id)).to be(false)
      expect(response).to redirect_to(games_path)
    end
  end

  describe "the game settings page's QR label" do
    let!(:catan) { user.game_templates.create!(name: "Catan") }

    it "shows an admin the label for the game's short link" do
      user.update!(role: :admin)

      get game_template_path(catan)
      expect(response.body).to include(qr_label_path(:game, game_id: catan.id), "rdjn.me/g/#{catan.short_key}")
    end

    it "is not shown to anyone else" do
      get game_template_path(catan)
      expect(response.body).not_to include("QR label")
    end
  end

  describe "DELETE /games/plays/:id" do
    it "takes the play out of the history, its Game event with it" do
      play = build_play(status: :finished)
      event = play.ensure_action_event!

      delete game_play_path(play.id)

      expect(GamePlay.exists?(play.id)).to be(false)
      expect(ActionEvent.exists?(event.id)).to be(false)
      expect(response).to redirect_to(games_path)
    end

    it "leaves a play someone else in the household recorded" do
      partner = create(:user)
      household = create(:chore_household, owner_user: partner)
      create(:chore_household_membership, chore_household: household, user: user)
      play = partner.game_plays.create!(name: "Catan", client_uuid: SecureRandom.uuid, status: :finished)

      get game_play_path(play.id)
      expect(response.body).not_to include("Delete this play")

      delete game_play_path(play.id)
      expect(GamePlay.exists?(play.id)).to be(true)
    end
  end

  describe "GET /g/:id" do
    let!(:catan) { user.game_templates.create!(name: "Catan") }

    it "opens New Game with the game picked, however the key is typed" do
      get game_path(catan.short_key.downcase)
      expect(response).to redirect_to(new_game_path(template_id: catan.id))
    end

    it "never opens a game by its id" do
      get game_path(catan.id)
      expect(response).not_to redirect_to(new_game_path(template_id: catan.id))
    end

    it "opens a game of it already going instead" do
      play = build_play(game_template_id: catan.id)

      get game_path(catan.short_key)
      expect(response).to redirect_to(game_play_path(play.id))
    end

    it "never opens a stranger's game" do
      risk = create(:user).game_templates.create!(name: "Risk")

      get game_path(risk.short_key)
      expect(response).not_to redirect_to(new_game_path(template_id: risk.id))
    end
  end

  describe "GET /games/legacy/:id" do
    it "renders a manually-logged event with no play" do
      event = user.action_events.create!(name: "Game", notes: "Risk", timestamp: 1.year.ago, data: { "players" => { "Rocco" => 10 } })

      get legacy_game_path(event.id)

      expect(response).to have_http_status(:success)
      expect(response.body).to include("Risk")
    end
  end

  describe "GET /games/player_colors" do
    it "returns the most recently seen colour per name" do
      build_play(players: [{ "name" => "Chelsea", "color" => "#aaaaaa" }], client_uuid: SecureRandom.uuid, created_at: 1.day.ago)
      build_play(players: [{ "name" => "chelsea", "color" => "#bbbbbb" }], client_uuid: SecureRandom.uuid, created_at: 1.hour.ago)

      get games_player_colors_path

      expect(response.parsed_body).to eq({ "chelsea" => "#bbbbbb" })
    end
  end

  describe "another user's play" do
    it "is not reachable" do
      other = create(:user)
      play = other.game_plays.create!(name: "X", client_uuid: SecureRandom.uuid, players: [])

      get game_play_path(play.id)

      expect(response).not_to have_http_status(:success)
    end
  end

  describe "the game settings page" do
    let(:template) { user.game_templates.create!(name: "Catan", dice: "2d6", scoring: :individual, win: :high) }

    def update!(overrides={})
      patch game_template_path(template), params: {
        game_template: {
          name:          "Catan",
          dice_choice:   "2d6",
          scoring:       "individual",
          win:           "high",
          auto_advance:  "1",
          score_presets: "",
          aliases:       "",
        }.merge(overrides),
      }
    end

    it "renders the settings with the game's history, hand-logged games included by alias" do
      template.update!(aliases: ["Settlers"])
      user.action_events.create!(name: "Game", notes: "Settlers", timestamp: 2.days.ago, data: { players: { "Rocco" => 10 } })

      get game_template_path(template)

      expect(response).to have_http_status(:success)
      expect(response.body).to include('value="Catan"')
      expect(response.body).to include("Settlers")
    end

    it "counts wins from scores for plays that never stored a winner" do
      build_play(game_template_id: template.id, status: :finished, final_scores: { "Rocco" => 9, "Chelsea" => 12 })
      user.action_events.create!(name: "Game", notes: "Catan", timestamp: 3.days.ago, data: { players: { "Rocco" => 10, "Chelsea" => 4 } })

      get game_template_path(template)

      expect(response.body).to match(/Chelsea.*1 win/m)
      expect(response.body).to match(/Rocco.*1 win/m)
    end

    it "saves an Other dice spec, quick point amounts and aliases typed as text" do
      update!(dice_choice: "other", dice_other: "3D6", score_presets: "1, 2, 10, 0, 2", aliases: "Settlers,\n Catan ,Settlers of Catan")

      template.reload
      expect(response).to redirect_to(game_template_path(template, saved: 1))
      expect(template.dice).to eq("3d6")
      expect(template.score_presets).to eq([{ "amount" => 1 }, { "amount" => 2 }, { "amount" => 10 }])
      expect(template.aliases).to eq(["Settlers", "Settlers of Catan"])
    end

    it "saves quick point buttons with names, written either way round, and shows them back" do
      update!(score_presets: "1, 3 Assimilate, Bloom 5, +2 Split Up")

      expect(template.reload.score_presets).to eq([
        { "amount" => 1 },
        { "amount" => 3, "label" => "Assimilate" },
        { "amount" => 5, "label" => "Bloom" },
        { "amount" => 2, "label" => "Split Up" },
      ])
      get game_template_path(template)
      expect(response.body).to include('value="1, 3 Assimilate, 5 Bloom, 2 Split Up"')
    end

    it "offers a new game the players from its most recent play, in their order and colors" do
      build_play(game_template_id: template.id, players: [{ "name" => "Saya", "color" => "#7fb87f" }])
      build_play(
        game_template_id: template.id,
        players:          [{ "name" => "Chelsea", "color" => "#a688bf" }, { "name" => "Rocco", "color" => "#7ba7cc" }],
      )

      get new_game_path

      templates = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-games-templates-json]").text)
      expect(templates.first["last_players"]).to eq([
        { "name" => "Chelsea", "color" => "#a688bf" },
        { "name" => "Rocco", "color" => "#7ba7cc" },
      ])
    end

    it "offers the quick point buttons to a new game" do
      template.update!(score_presets: [{ amount: 3, label: "Assimilate" }])

      get new_game_path

      templates = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-games-templates-json]").text)
      expect(templates.first["score_presets"]).to eq([{ "amount" => 3, "label" => "Assimilate" }])
    end

    it "keeps the old name as an alias on rename, so hand-logged games still count" do
      update!(name: "Catan Base", aliases: "Settlers")

      expect(template.reload.name).to eq("Catan Base")
      expect(template.aliases).to eq(["Settlers", "Catan"])
    end

    it "saves phases typed as lines, and the first player rule" do
      update!(phases: "Emerge #E8A83E: Nodes Pulse, Springs Yield\nSwarm (each player x2): 2, 1, 0", first_player: "lowest_score")

      template.reload
      expect(template.phases).to eq([
        { "name" => "Emerge", "color" => "#e8a83e", "steps" => ["Nodes Pulse", "Springs Yield"] },
        { "name" => "Swarm", "laps" => 2, "steps" => ["2", "1", "0"] },
      ])
      expect(template.first_player).to eq("lowest_score")
    end

    it "saves tags typed as text, and shows them back" do
      update!(tags: "Chill, #party,  chill")

      expect(template.reload.tags).to eq(["chill", "party"])
      get game_template_path(template)
      expect(response.body).to include('value="chill, party"')
    end

    it "leaves the notes alone when the settings form is saved without them" do
      template.update!(setup_notes: "Each player takes 3 slimes", order_notes: "Youngest first")

      update!(name: "Catan")

      expect(template.reload).to have_attributes(
        setup_notes: "Each player takes 3 slimes",
        order_notes: "Youngest first",
      )
    end

    it "hands the notes editor both notes, as written and as drawn" do
      template.update!(setup_notes: "Draw {{ players > 2 ? 5 : 4 }} cards")

      get game_template_path(template)

      notes = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-games-notes-json]").text)
      expect(notes["template_id"]).to eq(template.id)
      expect(notes["setup_notes"]).to eq("Draw {{ players > 2 ? 5 : 4 }} cards")
      expect(notes["setup_html_by_players"]["3"]).to include("Draw 5 cards")
    end

    it "saves setup notes from the settings form, and clears them when emptied" do
      update!(setup_notes: "Each player takes 3 slimes")
      expect(template.reload.setup_notes).to eq("Each player takes 3 slimes")

      update!(setup_notes: "  ")
      expect(template.reload.setup_notes).to be_nil
    end

    it "saves player order notes from the settings form, and clears them when emptied" do
      update!(order_notes: "Youngest goes first")
      expect(template.reload.order_notes).to eq("Youngest goes first")

      update!(order_notes: "  ")
      expect(template.reload.order_notes).to be_nil
    end

    it "clears the phases when the box is emptied" do
      template.update!(phases: [{ name: "Emerge" }])

      update!(phases: "")

      expect(template.reload.phases).to eq([])
    end

    it "clears the dice and turns auto-advance off" do
      update!(dice_choice: "", auto_advance: "0")

      template.reload
      expect(template.dice).to be_nil
      expect(template.auto_advance).to be(false)
    end

    it "refuses a dice spec it couldn't build buttons for, and keeps the old one" do
      update!(dice_choice: "other", dice_other: "two sixes")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(template.reload.dice).to eq("2d6")
    end

    it "deletes the saved game but keeps its plays" do
      play = build_play(game_template_id: template.id, status: :finished)

      delete game_template_path(template)

      expect(response).to redirect_to(games_path)
      expect(GameTemplate.exists?(template.id)).to be(false)
      expect(play.reload.game_template_id).to be_nil
    end

    it "does not show or change another user's game" do
      other = create(:user).game_templates.create!(name: "Risk", dice: "2d6")

      get game_template_path(other)
      expect(response).not_to have_http_status(:success)

      patch game_template_path(other), params: { game_template: { name: "Mine now", dice_choice: "" } }
      expect(other.reload).to have_attributes(name: "Risk", dice: "2d6")
    end
  end

  describe "a household's games" do
    let(:partner) { create(:user) }
    let!(:household) { create(:chore_household, owner_user: partner) }
    let!(:catan) { partner.game_templates.create!(name: "Catan", dice: "2d6") }

    before { create(:chore_household_membership, chore_household: household, user: user) }

    it "lists and starts a game saved by someone else in the household, but not a stranger's" do
      create(:user).game_templates.create!(name: "Risk")

      get games_path
      expect(response.body).to include("Catan")
      expect(response.body).not_to include("Risk")

      get new_game_path
      expect(response.body).to include("Catan")
    end

    it "lets them change the game but leaves deleting it to whoever saved it" do
      get game_template_path(catan)
      expect(response).to have_http_status(:success)
      expect(response.body).not_to include("Delete Catan")

      patch game_template_path(catan), params: {
        game_template: {
          name:        "Catan",
          dice_choice: "d20",
          scoring:     "individual",
          win:         "high",
        },
      }
      expect(catan.reload.dice).to eq("d20")

      delete game_template_path(catan)
      expect(response).to have_http_status(:forbidden)
      expect(GameTemplate.exists?(catan.id)).to be(true)
    end

    def partner_play(**attrs)
      partner.game_plays.create!({
        name:             "Catan",
        game_template_id: catan.id,
        client_uuid:      SecureRandom.uuid,
        started_at:       1.day.ago,
        status:           :finished,
        players:          [{ "name" => "Zelda" }, { "name" => "Link" }],
        winner_names:     ["Zelda"],
        final_scores:     { "Zelda" => 12, "Link" => 7 },
      }.merge(attrs))
    end

    it "shows plays anyone in the household recorded, in the history and the game's stats" do
      partner_play
      partner.action_events.create!(name: "Game", notes: "Azul", timestamp: 2.days.ago, data: nil)
      create(:user).game_plays.create!(
        name:        "Risk",
        client_uuid: SecureRandom.uuid,
        status:      :finished,
        players:     [{ "name" => "Ganon" }],
      )

      get games_path
      expect(response.body).to include("Zelda", "Azul")
      expect(response.body).not_to include("Risk")

      get game_template_path(catan)
      expect(response.body).to include("Zelda")
    end

    it "opens a play someone else recorded and plays it again, leaving its scores to them" do
      play = partner_play

      get game_play_path(play.id)
      expect(response).to have_http_status(:success)
      expect(response.body).to include("Zelda")
      expect(response.body).not_to include(edit_finish_game_play_path(play.id))

      get edit_finish_game_play_path(play.id)
      expect(response).not_to have_http_status(:success)

      expect { post replay_game_play_path(play.id) }.to change { user.game_plays.count }.by(1)
      expect(user.game_plays.last.players.pluck("name")).to eq(%w[Link Zelda])
    end

    it "leaves a play still going to the phone recording it" do
      play = partner_play(status: :active, winner_names: [], final_scores: {})

      get game_play_path(play.id)
      expect(response).not_to have_http_status(:success)

      get games_path
      expect(response.body).not_to include(game_play_path(play.id))
    end

    it "refuses a second game by the same name in the household" do
      post game_templates_path, params: { name: "catan" }

      expect(response).not_to have_http_status(:success)
      expect(user.game_templates.count).to eq(0)
    end

    it "colors players the way anyone in the household last colored them" do
      partner.game_plays.create!(
        name:        "Catan",
        client_uuid: SecureRandom.uuid,
        players:     [{ "name" => "Chelsea", "color" => "#d6609a" }],
      )

      get games_player_colors_path
      expect(response.parsed_body).to include("chelsea" => "#d6609a")
    end
  end
end
