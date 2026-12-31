Rails.application.routes.draw do
  draw(:renamed)
  use_doorkeeper

  # Answers once the app has booted. A deploy waits on it before sending anyone to a new copy.
  get "/up" => "rails/health#show", as: :rails_health_check

  get "/blockly" => "index#blockly"
  get "/icons" => "index#icons"
  get "/mtg-glossary" => "index#mtg_glossary"
  get "/lorcana-glossary" => "index#lorcana_glossary"
  get "/privacy-policy" => "index#privacy_policy", as: :privacy_policy
  get "/support" => "index#support", as: :support
  # The Agenda app's own short versions, which its sign-in page and the App Store link to.
  get "/privacy-policy/agenda" => "index#agenda_privacy_policy", as: :agenda_privacy_policy
  get "/support/agenda" => "index#agenda_support", as: :agenda_support
  get "/.well-known/apple-app-site-association" => "index#apple_app_site_association", format: false

  constraints subdomain: "sub" do
    get "/sub" => "index#sub"
  end

  constraints subdomain: "whisper" do
    root "whisper#show", as: :whisper_root
  end

  constraints subdomain: "fae" do
    root "fae#show", as: :fae_root
  end

  constraints subdomain: "familiar" do
    root "familiar#show", as: :familiar_root
    # The wall-tablet view. Its own path rather than a flag on the root so it
    # can be installed to a home screen as a separate app, and so the service
    # worker caches it as a shell in its own right.
    get "/kiosk" => "familiar#kiosk", as: :familiar_kiosk
    # Each pet's two install manifests, /suki.webmanifest for the chat and
    # /suki_kiosk.webmanifest for the wall view (see Familiar::Manifest).
    get "/:manifest.webmanifest" => "familiar#manifest", as: :familiar_manifest,
      constraints: { manifest: /[a-z]+(_kiosk)?/ }
    # The hearth: the same chrome-less surface as the kiosk, with one
    # category of chores as big circles instead of the ritual pad.
    #
    # Addressed by CONVERSATION rather than by category, because the thread is
    # already what decides the pet, the name, the palette and the voice - and
    # so that the same hearth opens on a phone and on the tablet by opening the
    # same URL. The bare path is the INDEX of the hearths you have; a new hearth
    # is POSTed there; a hearth opens at /hearth/:id.
    get  "/hearth" => "familiar#hearth_index", as: :familiar_hearth
    post "/hearth" => "familiar#create_hearth", as: :familiar_create_hearth
    # Each hearth installs under its own pet and reopens to itself (see
    # FamiliarController#hearth_manifest). Declared before the bare :id route — the
    # extra path segment keeps them distinct, but the specific one leads.
    get  "/hearth/:conversation_id/manifest.webmanifest" => "familiar#hearth_manifest", as: :familiar_hearth_manifest
    get  "/hearth/:conversation_id" => "familiar#hearth", as: :familiar_hearth_thread
    # The kitchen wall tablet: quick timers, keyboard-free recipes, its buttons.
    # On the Familiar host with the hearths, so the same worker keeps it offline.
    get   "/kitchen"               => "kitchen#show",          as: :kitchen
    get   "/kitchen/data"          => "kitchen#data",          as: :kitchen_data
    get   "/kitchen/settings"      => "kitchen#manage",        as: :kitchen_manage
    patch "/kitchen/settings"      => "kitchen#settings",      as: :kitchen_settings
    get   "/kitchen/recipes"       => "kitchen#recipe_choices", as: :kitchen_recipes
    patch "/kitchen/recipes/:id"   => "kitchen#show_recipe",   as: :kitchen_recipe
    get   "/kitchen/hass_entities" => "kitchen#hass_entities", as: :kitchen_hass_entities
    post  "/kitchen/sent/:key/taken" => "kitchen#taken",       as: :kitchen_sent_taken
    post  "/kitchen/pad/order"     => "kitchen#order_pad",     as: :kitchen_pad_order
    post   "/kitchen/quick_timers"     => "kitchen#save_quick_timer",    as: :kitchen_quick_timers
    patch  "/kitchen/quick_timers/:id" => "kitchen#save_quick_timer",    as: :kitchen_quick_timer
    delete "/kitchen/quick_timers/:id" => "kitchen#destroy_quick_timer"
    # The Menu tab: a meal dealt from its deck or rolled, saved to the plan.
    patch "/kitchen/menu/meal" => "menu#save_meal", as: :kitchen_menu_meal
    post  "/kitchen/menu/roll" => "menu#roll",      as: :kitchen_menu_roll
    # A button kept from the old list of lights is keyed by its entity id, dot
    # and all, until it's next saved.
    scope constraints: { id: %r{[^/]+} } do
      post   "/kitchen/buttons"           => "kitchen#save_button",    as: :kitchen_buttons
      patch  "/kitchen/buttons/:id"       => "kitchen#save_button",    as: :kitchen_button
      delete "/kitchen/buttons/:id"       => "kitchen#destroy_button"
      post   "/kitchen/buttons/:id/press" => "kitchen#press_button",   as: :kitchen_button_press
    end
  end

  post "tesla/api/1/vehicles/:vin/command/:command" => "vehicles#command"
  post "tesla/oauth2/v3/token" => "vehicles#token"
  get "tesla/switch" => "tesla_switch#show", as: :tesla_switch
  # One-tap controls linked from Slack posts. See Slack::Actions.
  get "slack/action/:name" => "slack_actions#show", as: :slack_action

  root "index#home"
  post "/talk" => "index#talk"
  post "/speak" => "speak#create", as: :speak
  post "proxy" => "proxy#proxy"
  get "map" => "index#map"
  get "json-lens" => "index#json_lens", as: :json_lens
  get "playground" => "index#playground"
  get "playground/:id" => "playground#show", as: :playground_project
  resource :ping, only: :create

  get "/whisper", to: redirect(subdomain: "whisper", path: "/")
  post "/whisper/log_vomit" => "whisper#log_vomit"

  post "/client_errors" => "client_errors#create", as: :client_errors

  get "/fae", to: redirect(subdomain: "fae", path: "/")

  get "/familiar", to: redirect(subdomain: "familiar", path: "/")
  get  "/familiar/kiosk", to: redirect(subdomain: "familiar", path: "/kiosk")
  get  "/familiar/hearth", to: redirect(subdomain: "familiar", path: "/hearth")
  patch "/familiar/hearth/tag" => "familiar#set_hearth_tag", as: :familiar_hearth_tag
  post  "/familiar/hearth/shared" => "familiar#set_hearth_shared", as: :familiar_hearth_shared
  post  "/familiar/hearth/chore_dreams" => "familiar#set_hearth_chore_dreams", as: :familiar_hearth_chore_dreams
  post  "/familiar/hearth/hidden" => "familiar#set_hearth_hidden", as: :familiar_hearth_hidden
  post  "/familiar/hearth/doer" => "familiar#set_hearth_doer", as: :familiar_hearth_doer
  post  "/familiar/pat" => "familiar#pat_familiar", as: :familiar_pat
  post  "/familiar/hearth/members" => "familiar#set_hearth_members", as: :familiar_hearth_members
  post  "/familiar/hearth/pins" => "familiar#set_hearth_pins", as: :familiar_hearth_pins
  post  "/familiar/hearth/list" => "familiar#set_hearth_list", as: :familiar_hearth_list
  post  "/familiar/hearth/list_items/:id/check" => "familiar#check_hearth_list_item", as: :familiar_hearth_list_item_check
  delete "/familiar/hearth/list_items/:id/check" => "familiar#uncheck_hearth_list_item"
  get   "/familiar/hearth/items" => "familiar#hearth_items", as: :familiar_hearth_items
  get   "/familiar/version" => "familiar#version", as: :familiar_version
  get   "/familiar/hearth/tags" => "familiar#hearth_tags", as: :familiar_hearth_tags
  # Credit buttons: custom hearth buttons that complete a chore crediting a chosen
  # household member. Managed from the hearth's settings; pressed from the hearth.
  get    "/familiar/hearth/buttons"           => "familiar#hearth_buttons",        as: :familiar_hearth_buttons
  post   "/familiar/hearth/buttons"           => "familiar#create_hearth_button",  as: :familiar_create_hearth_button
  patch  "/familiar/hearth/buttons/:id"       => "familiar#update_hearth_button",  as: :familiar_hearth_button
  delete "/familiar/hearth/buttons/:id"       => "familiar#delete_hearth_button"
  post   "/familiar/hearth/buttons/:id/press" => "familiar#press_hearth_button", as: :familiar_press_hearth_button
  # Spell buttons: a hearth button that CASTS a spell on a press (the Whisper
  # fed/quiet/nap/gone controls). See HearthSpellButton.
  post   "/familiar/hearth/spells/:id/press" => "familiar#press_hearth_spell", as: :familiar_press_hearth_spell
  # Managing them, from the hearth's settings: a button is a spell attached to it,
  # plus how it looks until the spell's own tile says otherwise.
  # A hearth's enchantments, for running offline: what the tablet keeps a copy
  # of, and the presses it already acted on, sent once it can reach the server.
  # See Familiar::HearthOffline.
  get    "/familiar/hearth/:conversation_id/enchantments" => "familiar/hearth_enchantments#show",
    as: :familiar_hearth_enchantments
  post   "/familiar/hearth/:conversation_id/enchantments/presses" => "familiar/hearth_enchantments#press",
    as: :familiar_hearth_enchantment_presses
  get    "/familiar/hearth/spell_buttons"     => "familiar#hearth_spell_buttons", as: :familiar_hearth_spell_buttons
  post   "/familiar/hearth/spell_buttons"     => "familiar#create_hearth_spell_button"
  post   "/familiar/hearth/spell_buttons/order" => "familiar#order_hearth_spell_buttons", as: :familiar_hearth_spell_buttons_order
  patch  "/familiar/hearth/spell_buttons/:id" => "familiar#update_hearth_spell_button", as: :familiar_hearth_spell_button
  delete "/familiar/hearth/spell_buttons/:id" => "familiar#delete_hearth_spell_button"
  post "/familiar/chore_cheer" => "familiar#chore_cheer", as: :familiar_chore_cheer
  post "/familiar/kiosk/conversation" => "familiar#pin_kiosk_conversation", as: :familiar_kiosk_conversation
  post "/familiar/primary/conversation" => "familiar#pin_primary_conversation", as: :familiar_primary_conversation
  get    "/familiar/messages"     => "familiar#messages",       as: :message_history
  post   "/familiar/messages"     => "familiar#create_message", as: :messages
  delete "/familiar/messages/:id" => "familiar#delete_message", as: :message
  post   "/familiar/messages/:id/report" => "familiar#report_message", as: :message_report
  post   "/familiar/messages/:id/retry"  => "familiar#retry_message",  as: :message_retry
  post   "/familiar/messages/:id/withdraw" => "familiar#withdraw_message", as: :message_withdraw
  post   "/familiar/messages/:id/react" => "familiar#react_message", as: :message_react
  post   "/familiar/uploads" => "familiar#uploads", as: :familiar_uploads
  # A production script's card in the thread: approved or skipped right there.
  post   "/familiar/production_scripts/:id/approve" => "familiar#approve_production_script", as: :familiar_approve_production_script
  post   "/familiar/production_scripts/:id/skip"    => "familiar#skip_production_script",    as: :familiar_skip_production_script
  get    "/familiar/spell_drafts/:id"                 => "familiar#spell_draft",                 as: :familiar_spell_draft
  post   "/familiar/spell_drafts/:id/:verb"           => "familiar#decide_spell_draft",          as: :familiar_decide_spell_draft,
    constraints: { verb: /approve|reject|dispel/ }
  # A QR label's card: the bytes for the printer beside the device, and the count of prints.
  get    "/familiar/label_prints/:id/job"   => "familiar#label_print_job",   as: :familiar_label_print_job
  post   "/familiar/label_prints/:id/:verb" => "familiar#label_print_press", as: :familiar_label_print_press,
    constraints: { verb: /printed|close/ }
  get  "/familiar/csrf" => "familiar#csrf",           as: :familiar_csrf
  post "/familiar/font_scale" => "familiar#font_scale",   as: :familiar_font_scale
  post "/familiar/pet_scale" => "familiar#pet_scale",     as: :familiar_pet_scale
  post "/familiar/affirmation_action" => "familiar#affirmation_action", as: :familiar_affirmation_action
  post "/familiar/timer_alerts" => "familiar#timer_alerts", as: :familiar_timer_alerts
  post "/familiar/voice" => "familiar#voice", as: :familiar_voice
  post "/familiar/voice_notes/:verb" => "familiar#voice_notes", as: :familiar_voice_notes,
    constraints: { verb: /add|undo|finish/ }
  get "/familiar/voice_notes/:id" => "familiar#voice_notes_raw", as: :familiar_voice_notes_raw
  get    "/familiar/conversations"     => "familiar#list_conversations",   as: :conversations
  post   "/familiar/conversations"     => "familiar#create_conversation",  as: :familiar_create_conversation
  patch  "/familiar/conversations/:id" => "familiar#update_conversation",  as: :conversation
  post   "/familiar/conversations/:id/read" => "familiar#read_conversation", as: :familiar_read_conversation
  post   "/familiar/conversations/:id/shell_key" => "familiar#shell_key", as: :familiar_shell_key
  delete "/familiar/conversations/:id" => "familiar#archive_conversation"
  get    "/familiar/claude_sessions"   => "familiar#claude_sessions",      as: :familiar_claude_sessions
  get    "/familiar/workspaces"        => "familiar#workspaces",           as: :mac_workspaces
  post   "/familiar/actions/:request_id/respond" => "familiar#respond_action", as: :conversation_action_respond
  post   "/familiar/actions/:request_id/dismiss" => "familiar#dismiss_action", as: :conversation_action_dismiss
  post   "/familiar/actions/:request_id/refresh" => "familiar#refresh_action", as: :conversation_action_refresh
  post   "/familiar/quick_action" => "familiar/quick_actions#create", as: :familiar_quick_action
  # Every question still waiting on an answer (Familiar::Waiting).
  get    "/familiar/waiting"           => "familiar/waiting#index", as: :familiar_waiting
  # Conditions still standing open (Familiar::Omens). `dismiss` lets go of one
  # without claiming it cleared - see the controller for why that matters.
  get    "/familiar/omens"             => "familiar/omens#index",   as: :omens
  post   "/familiar/omens/:id/dismiss" => "familiar/omens#dismiss", as: :omen_dismiss
  post   "/familiar/omens/:id/act"     => "familiar/omens#act", as: :omen_act
  # What the familiar changed, with a dispel on each call that can be walked back.
  get    "/familiar/activity"          => "familiar/activities#index", as: :familiar_activities
  # Everything a person did and what each thing set off, with dispel and recast.
  get    "/activity"                => "interactions#index",     as: :interactions
  post   "/activity/recast"         => "interactions#recast",    as: :interactions_recast
  post   "/activity/:id/dispel"     => "interactions#dispel",    as: :interaction_dispel
  post   "/familiar/activity/:id/dispel" => "familiar/activities#dispel", as: :familiar_activity_dispel
  get    "/familiar/timers"            => "familiar/timers#index",   as: :familiar_timers
  post   "/familiar/timers"            => "familiar/timers#create"
  post   "/familiar/timers/:id/pause"  => "familiar/timers#pause",   as: :familiar_timer_pause
  post   "/familiar/timers/:id/resume" => "familiar/timers#resume",  as: :familiar_timer_resume
  post   "/familiar/timers/:id/confirm" => "familiar/timers#confirm", as: :familiar_timer_confirm
  post   "/familiar/timers/:id/remaining" => "familiar/timers#remaining", as: :familiar_timer_remaining
  post   "/familiar/timers/:id/answer" => "familiar/timers#answer", as: :familiar_timer_answer
  # The wall screen that started a timer reporting its end, made while it had no
  # connection; the server runs what only it can, once.
  post   "/familiar/timers/:id/ended" => "familiar/timers#ended", as: :familiar_timer_ended
  delete "/familiar/timers/:id" => "familiar/timers#destroy", as: :familiar_timer
  get    "/familiar/rituals"         => "familiar/rituals#index", as: :rituals
  post   "/familiar/rituals"         => "familiar/rituals#create"
  # Before the :id routes so "arcana_actions" is never read as one.
  get    "/familiar/rituals/arcana_actions" => "familiar/rituals#arcana_actions", as: :ritual_arcana_actions
  get    "/familiar/rituals/talents" => "familiar/rituals#talents", as: :ritual_talents
  post   "/familiar/rituals/reorder" => "familiar/rituals#reorder", as: :rituals_reorder
  post   "/familiar/rituals/:id/run" => "familiar/rituals#run",     as: :ritual_run
  patch  "/familiar/rituals/:id"       => "familiar/rituals#update",  as: :ritual
  patch  "/familiar/rituals/:id/steps" => "familiar/rituals#steps",   as: :ritual_steps
  delete "/familiar/rituals/:id"       => "familiar/rituals#destroy"
  # Reminders and lookouts are separate tables but one list to the person, so
  # `type` picks the table and the pair is the identity.
  get    "/familiar/reminders" => "familiar/reminders#index", as: :familiar_reminders
  # Before the :type routes so "preview" is never read as a record type.
  post   "/familiar/reminders/preview" => "familiar/reminders#preview", as: :familiar_reminders_preview
  scope constraints: { type: /reminder|lookout/ } do
    patch  "/familiar/reminders/:type/:id" => "familiar/reminders#update", as: :familiar_reminder
    delete "/familiar/reminders/:type/:id" => "familiar/reminders#destroy"
  end

  namespace :internal do
    get "auth", to: "auth#check"
  end

  namespace :api do
    # The Familiar phone app. Bearer device token on everything; signing in is
    # the /app/login page.
    namespace :ios do
      delete :session, to: "sessions#destroy"
      get :web_session, to: "sessions#web_session"

      get :device, to: "devices#show"
      patch :device, to: "devices#update"
      post :builds, to: "builds#create"
      post "device/test_push", to: "devices#test_push"

      get :catalog, to: "catalog#show"
      get :lists, to: "lists#index"
      get :check_ins, to: "check_ins#index"
      get :logs, to: "logs#index"

      resources :submissions, only: [:create, :show]
      post :uploads, to: "submissions#uploads"
      post :voice_audio, to: "voice_audio#create"
      post :transcriptions, to: "transcriptions#create"
      post :calls, to: "calls#create"
      post "calls/:call/ended", to: "calls#ended", as: :call_ended
      post "calls/:call/answered", to: "calls#answered", as: :call_answered
      post "calls/:call/stopped", to: "calls#stopped", as: :call_stopped

      scope :widgets, controller: :widgets, as: :widgets do
        get "list/:id", action: :list
        get :agenda
        get "hearth/:id", action: :hearth
        get :buttons
        get :progress
        get :panels
        get "panels/:key/svg.png", action: :panel_svg, format: false, constraints: { key: %r{[^/]+} }
        get "panels/:key", action: :panel, constraints: { key: %r{[^/]+} }
        get "faces/:theme/:expression.png", action: :face, format: false
      end

      resources :timers, only: [:index] do
        member {
          post :pause
          post :resume
          post :confirm
          post :cancel
        }
      end

      resources :live_activities, only: [:create, :destroy], constraints: { id: %r{[^/]+} }
    end

    namespace :v1 do
      post :alexa, controller: :alexa

      resources :familiar_usages, only: [:create]

      # What the running app holds for an environment variable, as a fingerprint (env-fingerprint).
      resources :env_fingerprints, only: :create

      # A change to an app names the devices it needs installing on (bin/ios <app> needs).
      resources :app_installs, only: :create do
        # An app's install link, and when its TestFlight build ends, from its bin/testflight.
        patch :link, on: :collection
        patch :expiry, on: :collection
      end

      # What the familiar is doing in the background, reported by whatever is doing it.
      # `:key` is the caller's own name for the work rather than an id, because
      # a script that has just been restarted knows what it is working on and
      # not what row it made last time. The constraint keeps a colon (the
      # nesting convention) and refuses a dot, which routing would read as a
      # format suffix.
      resources(
        :background_processes,
        only:        [:index, :create, :update, :destroy],
        param:       :key,
        constraints: { key: %r{[^/.]+} },
      ) {
        post :tap, on: :member, action: :tapped
      }

      resources :lists, only: [:index, :show, :update, :create, :destroy] do
        post :reorder, on: :collection
        put :order_items, on: :member

        resources :list_items, only: [:index, :show, :update, :create, :destroy] do
          patch :update, on: :collection
          delete :destroy, on: :collection
        end

        resources :sections, only: [:index, :show, :update, :create, :destroy] do
          patch :update, on: :collection
          delete :destroy, on: :collection
        end
        # resources :user_lists, only: [:index, :create, :destroy], path: :users
      end
    end
  end

  resource :speak, only: [:show, :update], controller: :quick_actions, as: :user_dashboard do
    get :sync_badge
    get :render_widget
  end

  resources :list_builders, path: :stock do
    get :manifest, on: :member
    get "icon.png", on: :member, action: :icon, as: :icon
    post :toggle_item, on: :member
    patch :update_stock, on: :member
  end

  # The household's menu: dishes, how they pair, the week's plan. See Menu.
  get    "/menu"              => "menu#show",          as: :menu
  get    "/menu/data"         => "menu#data",          as: :menu_data
  get    "/menu/links"        => "menu#links",         as: :menu_links
  post   "/menu/dishes"       => "menu#create_dish",   as: :menu_dishes
  post   "/menu/dishes/order" => "menu#order_dishes",  as: :menu_dishes_order
  patch  "/menu/dishes/:id"   => "menu#update_dish",   as: :menu_dish
  delete "/menu/dishes/:id"   => "menu#destroy_dish"
  post   "/menu/roll"         => "menu#roll",          as: :menu_roll
  patch  "/menu/meal"         => "menu#save_meal",     as: :menu_meal
  patch  "/menu/energy"       => "menu#energy",        as: :menu_energy
  get    "/menu/shopping"     => "menu#shopping",      as: :menu_shopping
  post   "/menu/shopping"     => "menu#add_to_list",   as: :menu_shopping_add
  get    "/menu/ingredients"  => "menu#ingredients",     as: :menu_ingredients
  patch  "/menu/ingredients"  => "menu#mark_ingredient", as: :menu_mark_ingredient

  resources :meal_builders, path: :meals do
    get :manifest, on: :member
    get "icon.png", on: :member, action: :icon, as: :icon
  end

  resources :dashboards, only: [:show, :update], controller: :quick_actions do
    get "/create", on: :collection, action: :get_create
    get :sync_badge
    get :render_widget
  end
  resources :summons, only: [:index, :show, :update, :destroy] do
    # What a Search question's box reads as it is typed into, on the page and in the familiar.
    get :search, on: :collection
  end

  scope module: :users do
    get :login,         controller: :sessions,      action: :new
    get :signed_in,     controller: :sessions,      action: :signed_in
    post :login,        controller: :sessions,      action: :create
    get :logout,        controller: :sessions,      action: :destroy
    delete :logout,     controller: :sessions,      action: :destroy
    get :unbecome,      controller: :sessions,      action: :unbecome
    get "become/:id",   controller: :sessions,      action: :become, as: :become_user
    get :register,      controller: :registrations, action: :new
    post :register,     controller: :registrations, action: :create
    patch :register,    controller: :registrations, action: :create
    post :guest_signup, controller: :registrations, action: :guest_signup
  end

  resource :money_buckets, path: "/bucket"

  # Quest boards: a game's daily objectives as chore-style circles, one board
  # per game, or a trainer's workouts done in sets. A board lives on the phone; /quests/:id/state keeps a copy, and
  # hooks are the only per-tap calls (an ActionEvent or an Arcana invocation, and
  # their undo).
  get    "/quests"           => "quests#index", as: :quests
  post   "/quests"           => "quests#create"
  post   "/quests/hooks"     => "quests#hook", as: :quests_hooks
  delete "/quests/hooks/:id" => "quests#unhook", as: :quests_hook
  scope "/quests/:id", constraints: { id: /\d+/ } do
    get    "/"      => "quests#show", as: :quest_board
    patch  "/"      => "quests#update"
    delete "/"      => "quests#destroy"
    get    "/state" => "quests#state", as: :quest_board_state
    get    "/manifest.webmanifest" => "quests#manifest", as: :quest_board_manifest
    get    "/icon.png" => "quests#icon", as: :quest_board_icon
    put    "/state" => "quests#save", as: nil
  end

  # Chores / Pebbles gamification.
  #   /chores         — list-builder style grid (all chores, search, tap to complete)
  #   /chores/today   — checkbox/circle style (today's scheduled chores + carryovers)
  #   /chores/balance — balance, goals, multipliers, achievements, withdrawals
  get  "/chores"         => "chores#index",   as: :chores
  get  "/chores/today"   => "chores#today",   as: :chores_today
  get  "/chores/balance"        => "chores#balance",        as: :chores_balance
  get  "/chores/balance_data"   => "chores#balance_data",   as: :chores_balance_data
  get  "/chores/history"        => "chores#history",        as: :chores_history
  get  "/chores/archived"       => "chores#archived",       as: :chores_archived
  get  "/chores/groups"         => "chores#groups",         as: :chores_groups
  get  "/chores/recent_history" => "chores#recent_history", as: :chores_recent_history
  get  "/chores/csrf"           => "chores#csrf",           as: :chores_csrf
  get  "/chores/sync" => "chores#sync", as: :chores_sync
  get  "/chores/tags" => "chores#tags", as: :chores_tags
  get  "/chores/icons.json"      => "household_icons#index",     as: :chores_icons_index
  get  "/chores/icons/signature" => "household_icons#signature", as: :chores_icons_signature
  get  "/chores/icons"           => "household_icons#manage",    as: :chores_icons_manage
  # Record links: which record following which has been automated. Managed
  # here AND by talking to the familiar (`link_records` / `unlink_records`).
  get    "/chores/links"     => "record_links#index", as: :chores_links
  post   "/chores/links"     => "record_links#create"
  patch  "/chores/links/:id" => "record_links#update", as: :chores_link
  delete "/chores/links/:id" => "record_links#destroy"
  scope path: "chores", as: :chore_routes do
    resources :icons, only: [:create, :update, :destroy], controller: :household_icons
    get  "/new" => "chores#new", as: :new
    get  "/items/:id/edit" => "chores#edit",         as: :edit
    post "/items"        => "chores#create",         as: :items
    patch  "/items/:id"  => "chores#update",         as: :item
    put    "/items/:id"  => "chores#update"
    delete "/items/:id"  => "chores#destroy"
    post   "/items/:id/unarchive" => "chores#unarchive", as: :unarchive
    post   "/items/:chore_id/completion" => "chore_completions#create", as: :complete_item
    delete "/items/:chore_id/completion" => "chore_completions#destroy"
    post   "/items/:chore_id/anonymous_completion" => "chore_completions#anonymous_completion", as: :anonymous_complete_item
    post   "/items/:chore_id/skip"       => "chore_completions#skip", as: :skip_item
    delete "/items/:chore_id/skip"       => "chore_completions#unskip"
    post   "/items/:chore_id/dismiss"    => "chores#dismiss", as: :dismiss_item
    delete "/items/:chore_id/dismiss"    => "chores#undismiss"
    get    "/items/:id/state"            => "chores#state",              as: :item_state
    get    "/items/:id/history"          => "chores#chore_history",      as: :item_history
    patch  "/order"                      => "chores#reorder",            as: :reorder
    post   "/bulk"                       => "chores#bulk",               as: :bulk
    post   "/items/:id/dailies"          => "chores#pin_daily",          as: :pin_daily
    delete "/items/:id/dailies"          => "chores#unpin_daily",        as: :unpin_daily
    post   "/items/:id/mark_due"         => "chores#mark_due",            as: :mark_due
    delete "/items/:id/mark_due"         => "chores#unmark_due",          as: :unmark_due
    patch  "/dailies/order"              => "chores#reorder_dailies",    as: :reorder_dailies
    post   "/hot_picks/:chore_id/rotate" => "chores#rotate_hot_pick",    as: :rotate_hot_pick
    get    "/notification_preferences"   => "chores#notification_preferences",        as: :notification_preferences
    patch  "/notification_preferences"   => "chores#update_notification_preferences", as: :update_notification_preferences
    resources :completions, controller: :chore_completions, only: [:update, :destroy]
    resources :goals, controller: :chore_goals, only: [:create, :update, :destroy], as: :goals do
      post :reopen, on: :member
    end
    resources :streak_bonuses, controller: :chore_streak_bonuses, only: [:create, :update, :destroy], as: :streak_bonuses
    resources :withdrawals,   controller: :chore_withdrawals,    only: [:create, :update, :destroy], as: :withdrawals
    resources :transfers,     controller: :chore_transfers,      only: [:create, :update, :destroy], as: :transfers
  end

  # ============================================================
  # TIMERS PWA
  # /timers — inbox + per-page surfaces; offline-first via SW.
  # Server-authoritative end_at + Sidekiq TimerFireWorker ensures
  # timers fire whether or not the app is open or the device is on.
  # /t/:token — public, token-scoped share view (no auth).
  # ============================================================
  get  "/timers"            => "timers#index",  as: :timers
  get  "/timers/page/:slug" => "timers#page",   as: :timer_page
  get  "/timers/page/:slug/manifest.webmanifest" => "timers#page_manifest", as: :timer_page_manifest
  get  "/timers/page/:slug/icon.png" => "timers#page_icon", as: :timer_page_icon
  get  "/timers/sync"       => "timers#sync",   as: :timers_sync
  get  "/timers/csrf"       => "timers#csrf",   as: :timers_csrf

  scope path: "timers", as: :timer_routes do
    post   "/items"              => "timers#create",    as: :items
    patch  "/items/:id"          => "timers#update",    as: :item
    put    "/items/:id"          => "timers#update"
    delete "/items/:id"          => "timers#destroy"
    post   "/items/:id/start"    => "timers#start",     as: :start_item
    post   "/items/:id/pause"    => "timers#pause",     as: :pause_item
    post   "/items/:id/resume"   => "timers#resume",    as: :resume_item
    post   "/items/:id/reset"    => "timers#reset",     as: :reset_item
    post   "/items/:id/confirm"  => "timers#confirm",   as: :confirm_item
    post   "/items/:id/increment" => "timers#increment", as: :increment_item
    post   "/items/:id/advance"  => "timers#advance",   as: :advance_item
    patch  "/items/:id/layout"   => "timers#layout",    as: :layout_item
    patch  "/order"              => "timers#reorder",   as: :reorder
    # Collection-scoped, like /order: one request builds a whole board.
    post "/items/bulk" => "timers#bulk_create", as: :bulk_items

    resources :pages, controller: :timer_pages, only: [:create, :update, :destroy] do
      post :duplicate, on: :member
      resources :buttons, controller: :timer_page_buttons, only: [:create, :update, :destroy]
    end
    patch "/quick_buttons/order" => "timer_quick_buttons#reorder", as: :reorder_quick_buttons
    resources :quick_buttons, controller: :timer_quick_buttons, only: [:index, :create, :update, :destroy]
    resources :shares,        controller: :timer_shares,        only: [:create, :update, :destroy]
  end

  # Share tokens are 16 characters and up; a shorter `/t/...` redirects to a spell's invoke page.
  constraints(token: /[\w-]{16,}/) do
    get  "/t/:token"      => "timer_shares#show", as: :timer_share
    get  "/t/:token/sync" => "timer_shares#sync"
    post "/t/:token/:action_kind" => "timer_shares#act",
      constraints: { action_kind: /start|pause|resume|reset|confirm|increment|advance/ }
  end

  # ============================================================
  # GAME TRACKER PWA
  # /games — one phone, off to the side during a board game. Offline-first
  # via SW + localStorage queue (Timers pattern); no ActionCable, since
  # exactly one phone drives a given play. See
  # _scripts/plans/game_tracker_plan.md.
  # ============================================================
  get  "/games"                            => "games#index",            as: :games
  get  "/games/new"                        => "games#new",              as: :new_game
  get  "/games/plays/:id"                  => "games#show",             as: :game_play
  delete "/games/plays/:id"                => "games#destroy_play"
  get  "/games/plays/:id/finish"           => "games#edit_finish",      as: :edit_finish_game_play
  post "/games/plays/:id/replay"           => "games#replay",           as: :replay_game_play
  post "/games/plays/:client_uuid/sync"    => "games/sync#create",      as: :game_play_sync
  post "/games/plays/:client_uuid/finish"  => "games#finish",           as: :finish_game_play
  post "/games/plays/:client_uuid/abandon" => "games#abandon",          as: :abandon_game_play
  get  "/games/legacy/:id"                 => "games#legacy_show",      as: :legacy_game
  get  "/games/player_colors"              => "games#player_colors",    as: :games_player_colors
  post "/games/templates"                  => "games#upsert_template",  as: :game_templates
  get    "/games/templates/:id"            => "games#edit_template",    as: :game_template
  patch  "/games/templates/:id"            => "games#update_template"
  delete "/games/templates/:id"            => "games#destroy_template"
  get    "/games/templates/:id/setup"        => "games#show_setup", as: :game_template_setup
  patch  "/games/templates/:id/setup"        => "games#update_setup"
  post   "/games/templates/:id/setup_images" => "games#upload_setup_image", as: :game_template_setup_images
  get    "/games/setup_images/:id"           => "games#setup_image",        as: :game_setup_image
  get    "/g/:key"                           => "games#scan",               as: :game

  post "webhooks/tesla_telemetry" => "webhooks#tesla_telemetry"
  post "webhooks/tesla_local" => "webhooks#tesla_local"
  post "arcana/invoke(/:scope)" => "webhooks#invoke", as: :arcana_invoke
  # The scope in the query and no body at all: newer iOS Shortcuts send any
  # POST body in a form nginx refuses before it reaches the app.
  get "arcana/invoke(/:scope)" => "webhooks#invoke"
  post "arcana/cast(/:uuid)" => "webhooks#cast_spell", as: :arcana_cast
  get "arcana/cast(/:uuid)" => "webhooks#cast_spell"
  post "webhooks/battery" => "webhooks#battery"
  post "webhooks/report" => "webhooks#report"
  get "webhooks/local_ping" => "webhooks#local_ping"
  post "webhooks/local_ping" => "webhooks#local_ping"
  post "webhooks/proxy_heartbeat" => "webhooks#proxy_heartbeat"
  post "webhooks/jenkins" => "webhooks#jenkins"
  post "webhooks/post" => "webhooks#post"
  post "webhooks/email" => "webhooks#email"
  post "webhooks/ses_events" => "webhooks#ses_events"
  post "webhooks/sms" => "webhooks#sms"
  post "webhooks/github" => "webhooks#github"
  post "webhooks/speak" => "webhooks#speak"
  post  "webhooks/familiar"                  => "webhooks#familiar_create"
  # Above the `:id` patch/post pair so "say" can't be read as a message id.
  post  "webhooks/familiar/say"              => "webhooks#familiar_say"
  get   "webhooks/familiar/replies/:id"      => "webhooks#familiar_replies"
  post  "webhooks/familiar/photo"            => "webhooks#familiar_photo"
  post  "webhooks/familiar/job_mail"         => "webhooks#familiar_job_mail"
  post  "webhooks/familiar/mail"             => "webhooks#familiar_mail"
  patch "webhooks/familiar/:id"              => "webhooks#familiar_update"
  patch "webhooks/familiar/conversation/:id" => "webhooks#familiar_update_conversation"
  post  "webhooks/familiar/action"           => "webhooks#familiar_create_action"
  post  "webhooks/familiar/workspaces"       => "webhooks#mac_workspaces"
  post  "webhooks/familiar/claude_sessions"  => "webhooks#familiar_claude_sessions"
  post  "webhooks/familiar/amazon_orders"    => "webhooks#familiar_amazon_orders"
  get   "webhooks/transcriptions/waiting" => "recording_transcripts#waiting"
  post  "webhooks/transcriptions/:id"     => "recording_transcripts#update"
  get   "webhooks/model_prints/waiting"   => "model_prints#waiting"
  post  "webhooks/model_prints/:id"       => "model_prints#update"
  post  "webhooks/familiar/builds"           => "webhooks#familiar_create_build"
  patch "webhooks/familiar/builds/:id"       => "webhooks#familiar_update_build"
  get   "webhooks/familiar/handoffs"         => "webhooks#familiar_handoffs"
  post  "webhooks/familiar/handoffs"         => "webhooks#familiar_create_handoff"
  patch "webhooks/familiar/handoffs/:name"   => "webhooks#familiar_update_handoff"
  post  "webhooks/familiar/spell_drafts" => "webhooks#familiar_create_spell_draft"
  post  "webhooks/familiar/production_scripts"     => "webhooks#familiar_create_production_script"
  patch "webhooks/familiar/production_scripts/:id" => "webhooks#familiar_update_production_script"
  get   "webhooks/familiar/agenda"           => "webhooks#familiar_agenda"
  get   "webhooks/familiar/needs_you"        => "webhooks#familiar_needs_you"
  get   "webhooks/familiar/pulls"            => "webhooks#familiar_pulls"
  post  "webhooks/familiar/pulls"            => "webhooks#familiar_pulled"
  get   "webhooks/familiar/weather"          => "webhooks#familiar_weather"

  get "webhooks/uptime" => "webhooks#uptime"
  post "webhooks/uptime" => "webhooks#uptime"
  # Deprecated. This is list specific. Bad!
  post "webhooks/command" => "webhooks#list_command"
  get "webhooks/auth" => "webhooks#auth"
  get "webhooks/auth/:service" => "webhooks#auth"
  get "webhooks/oauth/:service" => "webhooks#auth"
  post "push_notification_subscribe" => "webhooks#push_notification_subscribe"
  post "push_notification_unsubscribe" => "webhooks#push_notification_unsubscribe"
  post "push_diagnostic" => "webhooks#push_diagnostic"

  get "dashboard" => "dashboard#show"
  resource :dashboard, controller: :dashboard, only: [:show] do
    get :demo, on: :collection
    collection do
      get :octoprint_session
    end
  end
  get "dashboard/:cell" => "dashboard#show", as: :dashboard_cell, constraints: { cell: /[A-Za-z0-9_-]+/ }

  resource :nfc, only: [:show]

  resources :emails, except: [:destroy, :edit] do
    post :batch, on: :collection
    # Served by position rather than filename: see Email#attachment_at.
    get "attachments/:index", to: "emails#attachment", as: :attachment, on: :member
  end
  resources :log_trackers, only: [:index, :show]
  post "/ips/ban" => "log_trackers#ban", as: :ban_ip

  resources :surveys
  resources :survey_responses

  resource :calc, only: [:show]

  resources :readings, only: [:index, :create]
  resources :reading_keys, only: [:update, :destroy]
  resources :reading_rules, only: [:create, :update, :destroy]

  resources :custom_charts do
    get :data, on: :member
    post :preview, on: :collection
    post :save_message, on: :collection
  end

  resources :action_events do
    get :calendar, on: :collection
    get :pullups, on: :collection
    get :feelings, on: :collection
    get :latest, on: :collection
  end

  resource :inventory, controller: :inventory_management do
    resources :boxes do
      collection do
        get :batch
      end
      resource :sharing, only: [:show, :update], controller: :box_sharings
    end
    get :export
    post :import
    post :restore
    delete :remove_image
    patch :default_sharing
  end
  get "/b/:id" => "inventory_management#box", as: :box

  resources :vows, path: "arcana/vows"

  # Interview tracker — one row per place you applied, a timeline of notes
  # under each. `/interviews` rather than `/job_applications` because the page
  # RECORDINGS THAT ARE NOT ON AN INTERVIEW YET. The laptop posts a call here
  # the moment it ends, before anything knows which interview it was - so these
  # cannot be nested under one. Filing, deleting, and refusing a source are all
  # done from the interview index, which is where they wait.
  resources :transcripts, only: [:create, :destroy] do
    post :attach, on: :member
    post :skip, on: :member
    collection do
      get :skips
      delete "skips/:skip_id", action: :unskip, as: :unskip
    end
  end
  # An unfiled recording's own page: the page a filed one has under its
  # interview, with filing it at the top.
  constraints(id: /\d+/) do
    get   "transcripts/:id"         => "job_transcripts#show", as: :loose_transcript
    patch "transcripts/:id"         => "job_transcripts#update"
    post  "transcripts/:id/tidy"    => "job_transcripts#tidy", as: :tidy_loose_transcript
    post  "transcripts/:id/debrief" => "job_transcripts#debrief", as: :debrief_loose_transcript
    post  "transcripts/:id/clean"   => "job_transcripts#clean", as: :clean_loose_transcript
  end

  # is the thing you open during a search, not the record it stores.
  # A picture pasted into a note's body, and the short path the markdown in it
  # points at. Not nested under a note: the add form uploads while the beat is
  # still being typed, so the application is the only thing that exists yet.
  post "/interviews/:id/note_images" => "job_applications#upload_note_image",
    as: :interview_note_images
  get "/interviews/note_images/:id" => "job_applications#note_image",
    as: :interview_note_image

  resources :interviews, controller: :job_applications, except: [:new, :edit] do
    post :merge, on: :member
    # The steps of this one's process, ticked or rewritten.
    patch :rubric, on: :member
    resources :notes, controller: :job_notes, only: [:create, :update, :destroy] do
      # Another go at the readable version, the same way a recording has one.
      post :clean, on: :member
    end
    resources :transcripts, controller: :job_transcripts, except: [:index, :new, :edit] do
      # Another pass over the words, another reading of how it went, and
      # another go at the readable version. Member routes because each is a
      # thing done to one recording rather than a page about it.
      post :tidy, on: :member
      post :debrief, on: :member
      post :clean, on: :member
    end
    # The brief written before an interview. Generated rather than typed, so
    # there is nothing to create here - it arrives, it is read, it gets
    # corrected where it is wrong, and a useless one gets deleted.
    resources :preps, controller: :interview_preps, only: [:show, :update, :destroy]
  end

  resource :summoners_war do
    get :runes
    resources :monsters
    resources :monster_skills
  end

  get :account, controller: :users
  get "account/device_login" => "users/device_logins#show", as: :device_login
  get "account/device_login/:id/status" => "users/device_logins#status", as: :device_login_status
  resources :app_devices, only: [:index, :show, :update, :destroy], path: "account/app_devices" do
    patch :install_link, on: :collection
    # Buttons inside the settings form post through it, so they carry its
    # PATCH method along with them.
    match :run, on: :member, via: [:post, :patch]
    match :test_push, on: :member, via: [:post, :patch]
  end
  # The Familiar app's own pages, opened in its web view.
  scope :app, as: :app do
    get :login, to: "app_sessions#new"
    post :login, to: "app_sessions#create"
    get :signup, to: "app_signups#new"
    post :signup, to: "app_signups#create"
    get :password, to: "app_passwords#new"
    post :password, to: "app_passwords#create"
    get "password/reset", to: "app_passwords#edit", as: :password_reset
    patch "password/reset", to: "app_passwords#update"
    get :commands, to: "app_pages#commands"
    get :compose, to: "app_pages#compose"
    get :share, to: "app_pages#share"
    get :settings, to: "app_pages#settings"
    get :hot_links, to: "app_hot_links#show"
    patch :hot_links, to: "app_hot_links#update"
    patch :hot_link_places, to: "app_hot_links#places"
    patch :hot_link_instead, to: "app_hot_links#instead"
    get :briefing, to: "app_briefing#show"
    patch :briefing, to: "app_briefing#update"
  end
  # A page of hot links on its own, by its name, light enough for any phone.
  resources :hot_link_pages, path: :hot_links, only: [:show, :create, :update, :destroy] do
    post :press, on: :member
  end
  # A hot link's icon drawn where there's no font or upload to draw it from:
  # a site icon by its name, a household upload by a signed address.
  get "/hot_link_icons/site/:name" => "hot_link_icons#site",
    as:          :hot_link_site_icon,
    constraints: { name: /ti-[\w-]+/, format: /svg|png/ }
  get "/hot_link_icons/:id" => "hot_link_icons#show", as: :hot_link_icon
  # /scan/:token — public, single-use sign-in link carried by the QR code.
  get "/scan/:token" => "users/device_logins#claim", as: :device_login_claim
  resources :api_keys, except: :show
  resources :users, only: [:new, :create, :update]
  resources :lists do
    collection {
      post :reorder
      post :changes
      post :sync
      patch :menu
    }
    member do
      get :manifest
      get "icon.png", action: :icon, as: :icon
      post :modify_from_message
      post :receive_update
    end
    resources :user_lists, only: [:index, :create, :destroy], path: :users
    resources :list_items
    resources :sections, only: [:edit, :create, :update, :destroy]
  end

  # Single agenda PWA — all views share one cache (AgendaStore), one
  # webmanifest (`agenda.webmanifest`, scope `/agenda`), one item
  # renderer (`agenda_item_renderer.js` + `agenda_items/_template`).
  # The views are pure shells; data flows in via `/agenda/sync/*`.
  #
  # Helpers are named after the VIEW (not the resource) for the singular
  # routes so they don't collide with the resourceful agenda_path(record).
  get "/agenda"        => "agendas#day",      as: :day
  get "/agenda/week"   => "agendas#week",     as: :week
  get "/agenda/month"  => "agendas#cal_month", as: :cal_month
  get "/agenda/manage" => "agendas#index",    as: :manage_agenda
  # Ahead of `resources :agendas` below, whose DELETE /agenda/:id would take it.
  get "/agenda/account"    => "agenda_accounts#show",    as: :agenda_account
  patch "/agenda/account"  => "agenda_accounts#update"
  delete "/agenda/account" => "agenda_accounts#destroy"

  # Time-grid week view (drag-to-create, current-time line). Lives at
  # /agenda/grid for now until the responsive merge with /agenda/week
  # lets one route flip between vertical-list (narrow) and time-grid
  # (wide) on viewport.
  get "/agenda/grid"   => "agendas#cal_week", as: :cal_week
  # The same week grid for a calendar on a wall and the Agenda app.
  get "/calendar"      => "agendas#cal_week", as: :calendar
  # The wall's month, which a calendar tablet opens to.
  get "/calendar/month" => "agendas#wall_month", as: :calendar_month
  # The link in a calendar invite's email, and where its sign-up lands.
  get "/calendar/join/:token" => "calendar_joins#show", as: :calendar_join
  post "/calendar/join/:token" => "calendar_joins#create"
  get "/calendar/welcome"     => "calendar_joins#welcome", as: :calendar_welcome
  # A calendar's sign-up link, which anyone who has it can open (Agenda#join_token).
  get "/calendar/link/:token"       => "calendar_links#show", as: :calendar_link
  post "/calendar/link/:token"      => "calendar_links#create"
  post "/calendar/link/:token/join" => "calendar_links#join", as: :join_calendar_link
  post "/agenda/test_push" => "agendas#test_push", as: :test_push_agenda

  # PWA service worker source. Must live at the scope root (/agenda_sw.js)
  # so the SW's effective scope can be `/agenda` — browsers reject a SW
  # whose script URL sits deeper than its requested scope.
  get "/agenda_sw.js" => "agendas#service_worker", as: :agenda_service_worker, format: false

  # Legacy redirects — older route names still serving deep links from
  # bookmarks, notifications, and Slack hints. 301 so browsers + bots
  # promote the new paths on next visit.
  get "/agenda/calendar"  => redirect { |_p, req| "/agenda/month?#{req.query_string}".chomp("?") }
  get "/agenda/cal"       => redirect("/agenda/grid")
  get "/agenda/cal/month" => redirect { |_p, req| "/agenda/month?#{req.query_string}".chomp("?") }
  get "/agenda/cal/week"  => redirect { |_p, req| "/agenda/grid?#{req.query_string}".chomp("?") }

  # Client-side calendar store — the Agenda PWA boots an empty shell,
  # hydrates from localStorage, then pulls a full snapshot here. Every
  # subsequent navigation (week→week, month→month) is a pure client state
  # change against the cached store; only mutations + Monitor deltas hit
  # the network. Lazy backfill for navigation further back than the
  # bootstrap window comes through #page.
  get "/agenda/sync/bootstrap" => "agenda_sync#bootstrap", as: :agenda_sync_bootstrap
  get "/agenda/sync/delta"     => "agenda_sync#delta",     as: :agenda_sync_delta
  get "/agenda/sync/page"      => "agenda_sync#page",      as: :agenda_sync_page
  post "/agenda/:id/resync" => "agendas#resync", as: :resync_agenda

  # Resourceful CRUD remapped onto /agenda/* (was /agendas/*). `except: :index`
  # because /agenda/manage above is the index. `except: :show` because there
  # is no "view one agenda" page — the day view shows them all aggregated.
  resources :agendas, path: "agenda", except: [:show, :index] do
    resources :people, only: [:index, :create, :update, :destroy], controller: :agenda_people do
      member {
        post :resend
        post :transfer
        post :testflight
      }
      # The calendar's sign-up link: made, or swapped for a new one, and turned off.
      collection {
        post :link
        delete :link, action: :unlink
      }
    end
    # Taking back an invite nobody has answered, from the People page.
    delete "invites/:invite_id" => "agenda_people#withdraw", as: :withdraw_invite
    resource :notification_setting, only: [:update], controller: :agenda_notification_settings
  end
  # The invites waiting on whoever is signed in, answered on the settings page.
  resources :agenda_share_invites, path: "agenda_invites", only: [] do
    member {
      post :accept
      post :ignore
    }
  end

  # Per-user filter state (hidden agendas, hide-completed, hide-tentative).
  # GET for initial hydrate; PATCH broadcasts the new snapshot to every
  # device the user has open.
  resource :agenda_preference, only: [:show, :update]

  # External-source agenda connection flow (currently: Google Calendar).
  #   `start_google`         — OAuth round-trip kickoff
  #   `new`                  — picker page (CTA if not authed, list of
  #                            calendars with per-row connect/disconnect
  #                            if authed)
  #   `connect_calendar`     — POST: create Agenda for one calendar
  #   `disconnect_calendar`  — DELETE: destroy Agenda + stop watch
  #   `destroy`              — disconnect everything (revoke token + wipe)
  resource :agenda_connection, only: [:new, :destroy]
  scope "agenda_connection", controller: :agenda_connections do
    get    "start/google"         => :start_google,        as: :start_google_agenda_connection
    post   "calendars/connect"    => :connect_calendar,    as: :connect_agenda_connection_calendar
    delete "calendars/disconnect" => :disconnect_calendar, as: :disconnect_agenda_connection_calendar
  end

  # Push-notification receiver for events.watch channels. Google POSTs here
  # whenever a watched calendar changes; the handler enqueues an incremental
  # sync keyed on the X-Goog-Channel-Id header.
  post "webhooks/google_calendar" => "webhooks#google_calendar"

  # Fetch-only endpoints — never navigated to, so they can sit outside the
  # PWA scope without breaking the installed-app experience.
  resources :agenda_items, only: [:create, :update, :destroy] do
    collection do
      get :search
    end
    member do
      post :restore
      post :respond
    end
    resources :guests, only: [:create, :update, :destroy], controller: :agenda_guests do
      post :contact, on: :member
    end
    resources :invitations, only: [:create, :destroy], controller: :agenda_invitations
    resource :reminder, only: [:update], controller: :agenda_reminders
  end
  resources :agenda_schedules, only: [:create, :update, :destroy]

  resources :cards, only: [] do
    collection do
      get :deck
    end
  end

  get :random, controller: :random, action: :index
  resources :gcode_splitter, only: [:index]
  resources :colors, only: [:index]
  resources :anonicons, only: [:index, :show], constraints: { id: /[0-9.a-zA-Z]+/ }
  resources :qr_labels, only: [:index, :show]
  resources :short_links, only: [:index, :create, :destroy], path: :links
  resources :invoices do
    post :preview, on: :collection
  end
  get :"svg-editor", controller: :svg_editors, action: :show

  resource :rlcraft, only: [:show, :update]

  resource :little_world, only: [:show] do
    post :save_location
    get :player_login
    get :character_builder
    post :change_clothes
    get :change_clothes, action: :load_character
  end

  namespace :arcana do
    get :/, action: :index, controller: :spells
    get "s/:id" => "spells#invoke"
    get :health, to: "health#show"
    resources :logs, only: [:index, :show] do
      post :replay, on: :member
      get :dashboard, on: :collection
    end
    post "spells/reorder", to: "spells#reorder", as: :reorder_spells
    resources :spells do
      post :cast, on: :member
      post :duplicate, on: :member
      post :shared_users, on: :member
      post :archive, on: :member
      post :unarchive, on: :member
      resources :logs, only: [:index, :show] do
        post :replay, on: :member
        get :dashboard, on: :collection
      end
    end
    resources :tomes, only: [:create, :update, :destroy] do
      post :toggle_collapsed, on: :member
    end
    resources :crystals
    resources :oracles, except: :show
    resources :ciphers, only: [:index, :create, :edit, :update, :destroy]
    resources :archetypes, only: [:index, :show, :create, :update, :destroy] do
      get "enchantments/:enchantment", action: :enchantment, on: :member, as: :enchantment
      post :paste, on: :collection
    end
    resources :instances, only: [:show, :create, :destroy] do
      member do
        post :shift
        post :force
        post :trait
        post :reset
        post :timer
      end
    end
    get "scrolls/:id" => "scrolls#show", as: :scroll
    get "forms/:id" => "forms#show", as: :form
    post "forms/:id" => "forms#submit"
  end
  get "s/:id" => "arcana/spells#invoke", as: :spell_invoke
  # Touchstones: a scan link on an NFC tag or a printed code. The path is what is
  # printed, so it never moves.
  get "r/:id" => "arcana/touchstones#show", as: :touchstone
  post "r/:id" => "arcana/touchstones#create"
  get "l/:key" => "short_links#visit", as: :short_link_visit
  # Must be after the `arcana` namespace so it doesn't overwrite existing routes.
  post "arcana/:uuid" => "webhooks#cast_spell"
  get "arcana/:uuid" => "webhooks#cast_spell"

  resources :climbs do
    patch :mark, on: :collection
  end

  namespace :bowling, as: nil do
    resources :bowlers, only: [:create] do
      get :throw_stats, on: :collection
    end
    resources :bowling_leagues, path: :leagues do
      get :tms, on: :member
    end
    resources :bowling_sets, path: :series do
      delete "bowler/:bowler_id", on: :member, action: :remove_bowler
    end
    resources :bowling_games, path: "/"
  end

  # One search box across every area: the page, and the JSON its dropdown reads.
  get "/search" => "search#show", as: :search
  resources :contacts, except: :show do
    resources :addresses, except: :show
    collection do
      get :lookup
      get :names
    end
  end
  resources :folders do
    get :search, on: :collection
  end
  resources :pages, except: :index do
    post :shared_users, on: :member
  end
  get "/pages", to: "folders#index"
  get "p/:key" => "pages#short_link", as: :page_short_link
  resources :recipes, param: :friendly_id do
    post :export_to_list, on: :member
    post :send_to_kitchen, on: :member
    get :print, on: :collection
  end

  resource :maze, only: [:show] do
    collection do
      post ":seed/solve", action: :solve
      match ":seed/solve", action: :preflight, via: :options
      post "/", action: :redirect
      get ".txt", action: "show"
      get ":seed", action: "show"
      get ":seed.txt", action: "show"
    end
  end

  require "sidekiq/web"
  require "sidekiq/cron/web"
  # constraints ->(req) { binding.pry } do
  constraints RoleConstraint.new(:admin) do
    mount ::Sidekiq::Web => "/sidekiq"
    mount ::PgHero::Engine, at: "pghero"
  end

  constraints MeConstraint.new do
    get "/system" => "system#index", as: :system
    get "/system/connections" => "system#connections", as: :system_connections
    get "/system/gpt_spending" => "system#gpt_spending", as: :system_gpt_spending
    get "/system/banking" => "system#banking", as: :system_banking
    post "/system/banking/import" => "system#import_statement", as: :system_bank_import
    patch "/system/banking/balance_keys" => "system#update_balance_keys",
      as: :system_bank_balance_keys
    post "/system/banking/import/inspect" => "system#inspect_statement",
      as: :system_bank_import_inspect
    # Above the `:id` patch so "transactions" can't be read as an account id.
    patch "/system/banking/transactions" => "system#bulk_update_transactions",
      as: :system_bank_transactions_bulk
    patch "/system/banking/transactions/:id" => "system#update_transaction",
      as: :system_bank_transaction
    patch "/system/banking/:id" => "system#update_bank_account", as: :system_bank_account
    get "/system/lore" => "system#lore", as: :system_lore
    patch "/system/lore/:id" => "system#update_lore", as: :system_lore_entry
    delete "/system/lore/:id" => "system#destroy_lore", as: :system_lore_destroy
    get "/system/feature_requests" => "system#feature_requests", as: :system_feature_requests
    patch "/system/feature_requests/:id" => "system#update_feature_request", as: :system_feature_request
    post "/system/feature_requests/:id/build" => "system#build_feature_request", as: :system_feature_request_build
    get "/system/errors" => "system#errors", as: :system_errors
    get "/system/mail" => "system#mail_deliveries", as: :system_mail_deliveries
    get "/system/mail/:id" => "system#mail_delivery", as: :system_mail_delivery
    get "/system/claude" => "system#claude", as: :system_claude
    post "/system/claude/:id/stop" => "system#stop_claude", as: :system_claude_stop
    post "/system/claude/:id/cancel" => "system#cancel_claude", as: :system_claude_cancel
    post "/system/claude/questions" => "system#claude_questions", as: :system_claude_questions
    get "/system/claude/sign_in" => "system#claude_sign_in", as: :system_claude_sign_in
    post "/system/claude/sign_in" => "system#claude_sign_in_step"
    post "/system/claude/:id/queue/:act" => "system#update_queue", as: :system_claude_queue
    post "/system/claude/:id/pulled" => "system#pulled_claude", as: :system_claude_pulled
    get "/system/production_scripts" => "system#production_scripts", as: :system_production_scripts
    get "/system/production_scripts/new" => "system#new_production_script", as: :system_new_production_script
    post "/system/production_scripts" => "system#create_production_script"
    get "/system/production_scripts/:id" => "system#production_script", as: :system_production_script
    patch "/system/production_scripts/:id" => "system#update_production_script"
    post "/system/production_scripts/:id/approve" => "system#approve_production_script",
      as: :system_production_script_approve
    post "/system/production_scripts/:id/skip" => "system#skip_production_script",
      as: :system_production_script_skip
    post "/system/production_scripts/:id/restore" => "system#restore_production_script",
      as: :system_production_script_restore
    # What an alert links to, so a Slack line ends at the whole row rather than
    # at as much of it as fitted in a message.
    get "/system/errors/:id" => "system#error", as: :system_error
    patch "/system/errors/:id/status" => "system#update_error_status", as: :system_error_status
    # Every companion's expressions and the mood values that pick each one,
    # drawn entirely from Familiar::Faces + Familiar::Themes so it is never out of
    # step with what the pets can actually do.
    get "/system/expressions" => "system#expressions", as: :system_expressions
    resources(
      :feature_roles,
      path: "/system/feature_roles",
      as:   :system_feature_roles,
      only: [:index, :create, :update, :destroy],
    ) do
      post :holders, action: :add_holder, on: :member, as: :holders
      delete "holders/:user_id", action: :remove_holder, on: :member, as: :holder
    end
  end
  # Everybody the constraint above turns away gets the About page instead of
  # a 404.
  get "/system(/*rest)", to: redirect("/playground/system")
  mount ::ActionCable.server => "/cable"
end
