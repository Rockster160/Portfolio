Rails.application.routes.draw do
  use_doorkeeper

  get "/blockly" => "index#blockly"
  get "/icons" => "index#icons"
  get "/mtg-glossary" => "index#mtg_glossary"
  get "/lorcana-glossary" => "index#lorcana_glossary"
  get "/privacy-policy" => "index#privacy_policy", as: :privacy_policy
  get "/support" => "index#support", as: :support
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

  constraints subdomain: "byte" do
    root "byte#show", as: :byte_root
    # The wall-tablet view. Its own path rather than a flag on the root so it
    # can be installed to a home screen as a separate app, and so the service
    # worker caches it as a shell in its own right.
    get "/kiosk" => "byte#kiosk", as: :byte_kiosk
    # Each pet's two install manifests, /suki.webmanifest for the chat and
    # /suki_kiosk.webmanifest for the wall view (see Buddy::Manifest).
    get "/:manifest.webmanifest" => "byte#manifest", as: :byte_manifest,
      constraints: { manifest: /[a-z]+(_kiosk)?/ }
    # The chore board: the same chrome-less surface as the kiosk, with one
    # category of chores as big circles instead of the routine pad.
    #
    # Addressed by CONVERSATION rather than by category, because the thread is
    # already what decides the pet, the name, the palette and the voice - and
    # so that the same board opens on a phone and on the tablet by opening the
    # same URL. The bare path is the INDEX of the boards you have; a new board
    # is POSTed there; a board opens at /board/:id.
    get  "/board" => "byte#board_index", as: :byte_board
    post "/board" => "byte#create_board", as: :byte_create_board
    # Each board installs under its own pet and reopens to itself (see
    # ByteController#board_manifest). Declared before the bare :id route — the
    # extra path segment keeps them distinct, but the specific one leads.
    get  "/board/:conversation_id/manifest.webmanifest" => "byte#board_manifest", as: :byte_board_manifest
    get  "/board/:conversation_id" => "byte#board", as: :byte_board_thread
  end

  post "tesla/api/1/vehicles/:vin/command/:command" => "vehicles#command"
  post "tesla/oauth2/v3/token" => "vehicles#token"
  get "tesla/switch" => "tesla_switch#show", as: :tesla_switch
  # One-tap controls linked from Slack posts. See Slack::Actions.
  get "slack/action/:name" => "slack_actions#show", as: :slack_action

  root "index#home"
  post "/talk" => "index#talk"
  post "/jarvis/command" => "jarvis#command"
  post "/jarvis" => "jarvis#command"
  post "proxy" => "proxy#proxy"
  post "/printer_control" => "printers#control"
  get "map" => "index#map"
  get "json-lens" => "index#json_lens", as: :json_lens
  get "playground" => "index#playground"
  get "playground/:id" => "playground#show", as: :playground_project
  resource :ping, only: :create

  get "/whisper", to: redirect(subdomain: "whisper", path: "/")
  post "/whisper/log_vomit" => "whisper#log_vomit"

  post "/client_errors" => "client_errors#create", as: :client_errors

  get "/fae", to: redirect(subdomain: "fae", path: "/")

  get "/byte", to: redirect(subdomain: "byte", path: "/")
  get  "/byte/kiosk", to: redirect(subdomain: "byte", path: "/kiosk")
  get  "/byte/board", to: redirect(subdomain: "byte", path: "/board")
  patch "/byte/board/tag" => "byte#set_board_tag", as: :byte_board_tag
  post  "/byte/board/shared" => "byte#set_board_shared", as: :byte_board_shared
  post  "/byte/board/chore_dreams" => "byte#set_board_chore_dreams", as: :byte_board_chore_dreams
  post  "/byte/board/hidden" => "byte#set_board_hidden", as: :byte_board_hidden
  post  "/byte/board/doer" => "byte#set_board_doer", as: :byte_board_doer
  post  "/byte/buddy/pat" => "byte#pat_buddy", as: :byte_buddy_pat
  post  "/byte/board/members" => "byte#set_board_members", as: :byte_board_members
  post  "/byte/board/pins" => "byte#set_board_pins", as: :byte_board_pins
  post  "/byte/board/list" => "byte#set_board_list", as: :byte_board_list
  post  "/byte/board/list_items/:id/check" => "byte#check_board_list_item", as: :byte_board_list_item_check
  delete "/byte/board/list_items/:id/check" => "byte#uncheck_board_list_item"
  get   "/byte/board/items" => "byte#board_items", as: :byte_board_items
  get   "/byte/version" => "byte#version", as: :byte_version
  get   "/byte/board/tags" => "byte#board_tags", as: :byte_board_tags
  # Credit buttons: custom board buttons that complete a chore crediting a chosen
  # household member. Managed from the board's settings; pressed from the board.
  get    "/byte/board/buttons"           => "byte#board_buttons",        as: :byte_board_buttons
  post   "/byte/board/buttons"           => "byte#create_board_button",  as: :byte_create_board_button
  patch  "/byte/board/buttons/:id"       => "byte#update_board_button",  as: :byte_board_button
  delete "/byte/board/buttons/:id"       => "byte#delete_board_button"
  post   "/byte/board/buttons/:id/press" => "byte#press_board_button",   as: :byte_press_board_button
  # Task buttons: a board button that RUNS a Jil task on a press (the Whisper
  # fed/quiet/nap/gone controls). See BoardTaskButton.
  post   "/byte/board/tasks/:id/press"   => "byte#press_board_task",     as: :byte_press_board_task
  # Managing them, from the board's settings: a button is a task attached to it,
  # plus how it looks until the task's own tile says otherwise.
  get    "/byte/board/task_buttons"     => "byte#board_task_buttons",       as: :byte_board_task_buttons
  post   "/byte/board/task_buttons"     => "byte#create_board_task_button"
  post   "/byte/board/task_buttons/order" => "byte#order_board_task_buttons", as: :byte_board_task_buttons_order
  patch  "/byte/board/task_buttons/:id" => "byte#update_board_task_button", as: :byte_board_task_button
  delete "/byte/board/task_buttons/:id" => "byte#delete_board_task_button"
  post "/byte/chore_cheer" => "byte#chore_cheer", as: :byte_chore_cheer
  post "/byte/kiosk/conversation" => "byte#pin_kiosk_conversation", as: :byte_kiosk_conversation
  post "/byte/primary/conversation" => "byte#pin_primary_conversation", as: :byte_primary_conversation
  get    "/byte/messages"     => "byte#messages",       as: :byte_message_history
  post   "/byte/messages"     => "byte#create_message", as: :byte_messages
  delete "/byte/messages/:id" => "byte#delete_message", as: :byte_message
  post   "/byte/messages/:id/report" => "byte#report_message", as: :byte_message_report
  post   "/byte/messages/:id/retry"  => "byte#retry_message",  as: :byte_message_retry
  post   "/byte/messages/:id/withdraw" => "byte#withdraw_message", as: :byte_message_withdraw
  post   "/byte/messages/:id/react"  => "byte#react_message",  as: :byte_message_react
  post   "/byte/uploads" => "byte#uploads", as: :byte_uploads
  # A production script's card in the thread: approved or skipped right there.
  post   "/byte/production_scripts/:id/approve" => "byte#approve_production_script", as: :byte_approve_production_script
  post   "/byte/production_scripts/:id/skip"    => "byte#skip_production_script",    as: :byte_skip_production_script
  post   "/byte/jil_drafts/:id/:verb"           => "byte#decide_jil_draft",          as: :byte_decide_jil_draft,
    constraints: { verb: /approve|reject|undo/ }
  get  "/byte/csrf"     => "byte#csrf",           as: :byte_csrf
  post "/byte/font_scale" => "byte#font_scale",   as: :byte_font_scale
  post "/byte/pet_scale" => "byte#pet_scale",     as: :byte_pet_scale
  post "/byte/affirmation_action" => "byte#affirmation_action", as: :byte_affirmation_action
  post "/byte/timer_alerts" => "byte#timer_alerts", as: :byte_timer_alerts
  post "/byte/voice" => "byte#voice", as: :byte_voice
  post "/byte/voice_notes/:verb" => "byte#voice_notes", as: :byte_voice_notes,
    constraints: { verb: /add|undo|finish/ }
  get "/byte/voice_notes/:id" => "byte#voice_notes_raw", as: :byte_voice_notes_raw
  get    "/byte/conversations"     => "byte#list_conversations",   as: :byte_conversations
  post   "/byte/conversations"     => "byte#create_conversation",  as: :byte_create_conversation
  patch  "/byte/conversations/:id" => "byte#update_conversation",  as: :byte_conversation
  post   "/byte/conversations/:id/read" => "byte#read_conversation", as: :byte_read_conversation
  delete "/byte/conversations/:id" => "byte#archive_conversation"
  get    "/byte/claude_sessions"   => "byte#claude_sessions",      as: :byte_claude_sessions
  get    "/byte/workspaces"        => "byte#workspaces",           as: :byte_workspaces
  post   "/byte/actions/:request_id/respond" => "byte#respond_action", as: :byte_action_respond
  post   "/byte/actions/:request_id/dismiss" => "byte#dismiss_action", as: :byte_action_dismiss
  post   "/byte/actions/:request_id/refresh" => "byte#refresh_action", as: :byte_action_refresh
  post   "/buddy/quick_action"               => "buddy/quick_actions#create", as: :buddy_quick_action
  # Conditions still standing open (Buddy::Alerts). `dismiss` lets go of one
  # without claiming it cleared - see the controller for why that matters.
  get    "/buddy/alerts"             => "buddy/alerts#index",   as: :buddy_alerts
  post   "/buddy/alerts/:id/dismiss" => "buddy/alerts#dismiss", as: :buddy_alert_dismiss
  post   "/buddy/alerts/:id/act"     => "buddy/alerts#act", as: :buddy_alert_act
  # What Buddy changed, with an undo on each call that can be walked back.
  get    "/buddy/activity"          => "buddy/activities#index", as: :buddy_activities
  # Everything a person did and what each thing set off, with undo and redo.
  get    "/activity"                => "interactions#index",     as: :interactions
  post   "/activity/redo"           => "interactions#redo",      as: :interactions_redo
  post   "/activity/:id/undo"       => "interactions#undo",      as: :interaction_undo
  post   "/buddy/activity/:id/undo" => "buddy/activities#undo",  as: :buddy_activity_undo
  get    "/buddy/timers"            => "buddy/timers#index",   as: :buddy_timers
  post   "/buddy/timers/:id/pause"  => "buddy/timers#pause",   as: :buddy_timer_pause
  post   "/buddy/timers/:id/resume" => "buddy/timers#resume",  as: :buddy_timer_resume
  post   "/buddy/timers/:id/confirm" => "buddy/timers#confirm", as: :buddy_timer_confirm
  post   "/buddy/timers/:id/answer" => "buddy/timers#answer",  as: :buddy_timer_answer
  delete "/buddy/timers/:id" => "buddy/timers#destroy", as: :buddy_timer
  get    "/buddy/routines"         => "buddy/routines#index", as: :buddy_routines
  post   "/buddy/routines"         => "buddy/routines#create"
  # Before the :id routes so "jil_actions" is never read as one.
  get    "/buddy/routines/jil_actions" => "buddy/routines#jil_actions", as: :buddy_routine_jil_actions
  get    "/buddy/routines/tools" => "buddy/routines#tools", as: :buddy_routine_tools
  post   "/buddy/routines/reorder" => "buddy/routines#reorder", as: :buddy_routines_reorder
  post   "/buddy/routines/:id/run" => "buddy/routines#run",     as: :buddy_routine_run
  patch  "/buddy/routines/:id"       => "buddy/routines#update",  as: :buddy_routine
  patch  "/buddy/routines/:id/steps" => "buddy/routines#steps",   as: :buddy_routine_steps
  delete "/buddy/routines/:id"       => "buddy/routines#destroy"
  # Reminders and watches are separate tables but one list to the person, so
  # `type` picks the table and the pair is the identity.
  get    "/buddy/reminders" => "buddy/reminders#index", as: :buddy_reminders
  # Before the :type routes so "preview" is never read as a record type.
  post   "/buddy/reminders/preview" => "buddy/reminders#preview", as: :buddy_reminders_preview
  scope constraints: { type: /reminder|watch/ } do
    patch  "/buddy/reminders/:type/:id" => "buddy/reminders#update", as: :buddy_reminder
    delete "/buddy/reminders/:type/:id" => "buddy/reminders#destroy"
  end

  namespace :internal do
    get "auth", to: "auth#check"
  end

  namespace :api do
    # The Buddy phone app. Bearer device token on everything; signing in is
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
        get "board/:id", action: :board
        get :buttons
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

      resources :buddy_usages, only: [:create]

      # A change to an app names the devices it needs installing on (bin/ios <app> needs).
      resources :app_installs, only: :create

      # What Byte is doing in the background, reported by whatever is doing it.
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

  resource :jarvis, only: [:show, :update], controller: :quick_actions, as: :user_dashboard do
    get :sync_badge
    get :render_widget
  end

  resources :list_builders, path: :stock do
    get :manifest, on: :member
    get "icon.png", on: :member, action: :icon, as: :icon
    post :toggle_item, on: :member
    patch :update_stock, on: :member
  end
  # Where stock pages used to live. A 308 keeps the method, so a page or home
  # screen app still open on the old address goes on saving to the new one.
  match "/jarvis/list_builders(/*rest)",
    format: false,
    via:    :all,
    to:     redirect(status: 308) { |params, request|
      path = ["/stock", params[:rest]].compact.join("/")
      request.query_string.present? ? "#{path}?#{request.query_string}" : path
    }

  resources :meal_builders, path: :meals do
    get :manifest, on: :member
    get "icon.png", on: :member, action: :icon, as: :icon
  end
  # Where meal pages used to live, sent on the same way as stock pages.
  match "/jarvis/meal_builders(/*rest)",
    format: false,
    via:    :all,
    to:     redirect(status: 308) { |params, request|
      path = ["/meals", params[:rest]].compact.join("/")
      request.query_string.present? ? "#{path}?#{request.query_string}" : path
    }

  resources :dashboards, only: [:show, :update], controller: :quick_actions do
    get "/create", on: :collection, action: :get_create
    get :sync_badge
    get :render_widget
  end
  resources :prompts, only: [:index, :show, :update, :destroy], path: :prompts do
    # What a Search question's box reads as it is typed into, on the page and in Byte.
    get :search, on: :collection
  end

  scope module: :users do
    get :login,         controller: :sessions,      action: :new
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
  # hooks are the only per-tap calls (an ActionEvent or a Jil trigger, and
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
  # here AND by talking to Byte (`link_records` / `unlink_records`).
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

  # Share tokens are long; a short `/t/...` is a task's trigger page, further down.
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
  patch  "/games/templates/:id/setup"        => "games#update_setup",       as: :game_template_setup
  post   "/games/templates/:id/setup_images" => "games#upload_setup_image", as: :game_template_setup_images
  get    "/games/setup_images/:id"           => "games#setup_image",        as: :game_setup_image
  get    "/g/:key"                           => "games#scan",               as: :game

  post "webhooks/tesla_telemetry" => "webhooks#tesla_telemetry"
  post "webhooks/tesla_local" => "webhooks#tesla_local"
  post "jil/trigger/:trigger" => "webhooks#jil"
  post "jil/trigger" => "webhooks#jil"
  # The trigger in the query and no body at all: newer iOS Shortcuts send any
  # POST body in a form nginx refuses before it reaches the app.
  get "jil/trigger/:trigger" => "webhooks#jil"
  get "jil/trigger" => "webhooks#jil"
  post "webhooks/jil(/:uuid)" => "webhooks#execute_task"
  get "webhooks/jil(/:uuid)" => "webhooks#execute_task"
  post "webhooks/battery" => "webhooks#battery"
  post "webhooks/report" => "webhooks#report"
  get "webhooks/local_ping" => "webhooks#local_ping"
  post "webhooks/local_ping" => "webhooks#local_ping"
  post "webhooks/proxy_heartbeat" => "webhooks#proxy_heartbeat"
  post "webhooks/jenkins" => "webhooks#jenkins"
  post "webhooks/post" => "webhooks#post"
  post "webhooks/email" => "webhooks#email"
  post "webhooks/sms" => "webhooks#sms"
  post "webhooks/github" => "webhooks#github"
  post "webhooks/speak" => "webhooks#speak"
  post  "webhooks/byte"                  => "webhooks#byte_create"
  # Above the `:id` patch/post pair so "say" can't be read as a message id.
  post  "webhooks/byte/say"              => "webhooks#byte_say"
  post  "webhooks/byte/photo"            => "webhooks#byte_photo"
  post  "webhooks/byte/job_mail"         => "webhooks#byte_job_mail"
  post  "webhooks/byte/mail"             => "webhooks#byte_mail"
  patch "webhooks/byte/:id"              => "webhooks#byte_update"
  patch "webhooks/byte/conversation/:id" => "webhooks#byte_update_conversation"
  post  "webhooks/byte/action"           => "webhooks#byte_create_action"
  post  "webhooks/byte/workspaces"       => "webhooks#byte_workspaces"
  post  "webhooks/byte/claude_sessions"  => "webhooks#byte_claude_sessions"
  post  "webhooks/byte/amazon_orders"    => "webhooks#byte_amazon_orders"
  get   "webhooks/transcriptions/waiting" => "recording_transcripts#waiting"
  post  "webhooks/transcriptions/:id"     => "recording_transcripts#update"
  post  "webhooks/byte/builds"           => "webhooks#byte_create_build"
  patch "webhooks/byte/builds/:id"       => "webhooks#byte_update_build"
  post  "webhooks/byte/jil_drafts"             => "webhooks#byte_create_jil_draft"
  post  "webhooks/byte/production_scripts"     => "webhooks#byte_create_production_script"
  patch "webhooks/byte/production_scripts/:id" => "webhooks#byte_update_production_script"
  get   "webhooks/byte/agenda"           => "webhooks#byte_agenda"
  get   "webhooks/byte/needs_you"        => "webhooks#byte_needs_you"
  get   "webhooks/byte/pulls"            => "webhooks#byte_pulls"
  post  "webhooks/byte/pulls"            => "webhooks#byte_pulled"
  get   "webhooks/byte/weather"          => "webhooks#byte_weather"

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
    end
    get :export
    post :import
    post :restore
    post :attach_image
    delete :remove_image
  end
  get "/b/:id" => "inventory_management#box", as: :box

  resources :scheduled_tasks, path: :schedules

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
  # The Buddy app's own pages, opened in its web view.
  scope :app, as: :app do
    get :login, to: "app_sessions#new"
    post :login, to: "app_sessions#create"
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

  # Time-grid week view (drag-to-create, current-time line). Lives at
  # /agenda/grid for now until the responsive merge with /agenda/week
  # lets one route flip between vertical-list (narrow) and time-grid
  # (wide) on viewport.
  get "/agenda/grid"   => "agendas#cal_week", as: :cal_week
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
    resources :shares, only: [:create, :update, :destroy], controller: :agenda_shares
    resource :notification_setting, only: [:update], controller: :agenda_notification_settings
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
  resources :invoices, except: [:new]
  get :"svg-editor", controller: :svg_editors, action: :show

  resource :rlcraft, only: [:show, :update]

  resource :little_world, only: [:show] do
    post :save_location
    get :player_login
    get :character_builder
    post :change_clothes
    get :change_clothes, action: :load_character
  end

  namespace :jil do
    get :/, action: :index, controller: :tasks
    get "t/:id" => "tasks#trigger"
    get :health, to: "health#show"
    resources :executions, only: [:index, :show] do
      post :replay, on: :member
      get :dashboard, on: :collection
    end
    post "tasks/reorder", to: "tasks#reorder", as: :reorder_tasks
    resources :tasks do
      post :run, on: :member
      post :duplicate, on: :member
      post :shared_users, on: :member
      post :archive, on: :member
      post :unarchive, on: :member
      resources :executions, only: [:index, :show] do
        post :replay, on: :member
        get :dashboard, on: :collection
      end
    end
    resources :task_folders, only: [:create, :update, :destroy] do
      post :toggle_collapsed, on: :member
    end
    resources :user_cache, path: :cache
    resources :gpt_presets, path: :gpt, except: :show
    resources :secrets, only: [:index, :create, :edit, :update, :destroy]
    resources :classes, only: [:index, :show, :create, :update, :destroy] do
      get "machines/:machine", action: :machine, on: :member, as: :machine
      post :paste, on: :collection
    end
    resources :objects, only: [:show, :create, :destroy] do
      member do
        post :fire
        post :force
        post :value
        post :reset
        post :timer
      end
    end
  end
  get "t/:id" => "jil/tasks#trigger", as: :task_trigger
  get "r/:id" => "jil/scan_runs#show", as: :task_scan_run
  post "r/:id" => "jil/scan_runs#create"
  get "l/:key" => "short_links#visit", as: :short_link_visit
  get "jil/p/:id" => "jil/pages#show", as: :jil_page
  get "jil/f/:id" => "jil/forms#show", as: :jil_form
  post "jil/f/:id" => "jil/forms#submit"
  # Must be after `jil` namespace so it doesn't overwrite existing routes
  post "jil/:uuid" => "webhooks#execute_task"
  get "jil/:uuid" => "webhooks#execute_task"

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
    get "/system/memories" => "system#memories", as: :system_memories
    patch "/system/memories/:id" => "system#update_memory", as: :system_memory
    delete "/system/memories/:id" => "system#destroy_memory", as: :system_memory_destroy
    get "/system/feature_requests" => "system#feature_requests", as: :system_feature_requests
    patch "/system/feature_requests/:id" => "system#update_feature_request", as: :system_feature_request
    post "/system/feature_requests/:id/build" => "system#build_feature_request", as: :system_feature_request_build
    get "/system/errors" => "system#errors", as: :system_errors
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
    # drawn entirely from Buddy::Faces + Buddy::Themes so it is never out of
    # step with what the pets can actually do.
    get "/system/expressions" => "system#expressions", as: :system_expressions
  end
  # Everybody the constraint above turns away gets the About page instead of
  # a 404.
  get "/system(/*rest)", to: redirect("/playground/system")
  mount ::ActionCable.server => "/cable"
end
