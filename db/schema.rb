# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.0].define(version: 2026_12_29_061028) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pg_stat_statements"
  enable_extension "uuid-ossp"

  create_table "action_events", id: :serial, force: :cascade do |t|
    t.text "name"
    t.integer "user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "timestamp", precision: nil
    t.text "notes"
    t.integer "streak_length"
    t.jsonb "data"
    t.index ["user_id", "timestamp"], name: "index_action_events_on_user_id_and_timestamp", order: { timestamp: :desc }
    t.index ["user_id"], name: "index_action_events_on_user_id"
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", precision: nil, null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "addresses", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "contact_id"
    t.boolean "primary"
    t.text "icon"
    t.text "label"
    t.text "street"
    t.float "lat"
    t.float "lng"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_addresses_on_contact_id"
    t.index ["user_id"], name: "index_addresses_on_user_id"
  end

  create_table "agenda_guests", force: :cascade do |t|
    t.bigint "agenda_item_id", null: false
    t.bigint "contact_id"
    t.integer "status", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "name"
    t.index ["agenda_item_id", "contact_id"], name: "index_agenda_guests_on_agenda_item_id_and_contact_id", unique: true
    t.index ["contact_id"], name: "index_agenda_guests_on_contact_id"
  end

  create_table "agenda_invitations", force: :cascade do |t|
    t.bigint "agenda_item_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id"
    t.integer "status", default: 0, null: false
    t.datetime "responded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agenda_item_id", "user_id"], name: "index_agenda_invitations_on_agenda_item_id_and_user_id", unique: true
    t.index ["invited_by_id"], name: "index_agenda_invitations_on_invited_by_id"
    t.index ["user_id"], name: "index_agenda_invitations_on_user_id"
  end

  create_table "agenda_items", force: :cascade do |t|
    t.bigint "agenda_id", null: false
    t.bigint "agenda_schedule_id"
    t.integer "kind", null: false
    t.datetime "start_at", null: false
    t.datetime "end_at"
    t.datetime "completed_at"
    t.datetime "detached_at"
    t.string "name", null: false
    t.text "notes"
    t.string "location"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "color"
    t.text "invocation_expression"
    t.datetime "notified_at"
    t.datetime "original_start_at"
    t.text "external_uid"
    t.text "external_etag"
    t.datetime "external_updated_at"
    t.boolean "all_day", default: false, null: false
    t.datetime "locally_modified_at"
    t.string "local_color"
    t.datetime "cancelled_at"
    t.integer "status", default: 0, null: false
    t.datetime "fired_at"
    t.datetime "ended_fired_at"
    t.jsonb "metadata", default: {}, null: false
    t.integer "arrive_early_minutes", default: 0, null: false
    t.string "client_mutation_id"
    t.string "travel_nav_address"
    t.string "travel_by", default: "car", null: false
    t.bigint "chore_id"
    t.index ["agenda_id", "external_uid"], name: "index_agenda_items_on_agenda_external_uid", unique: true, where: "(external_uid IS NOT NULL)"
    t.index ["agenda_id", "start_at"], name: "index_agenda_items_on_agenda_id_and_start_at"
    t.index ["agenda_id", "updated_at"], name: "index_agenda_items_on_agenda_id_and_updated_at"
    t.index ["agenda_id"], name: "index_agenda_items_on_agenda_id"
    t.index ["agenda_schedule_id", "start_at"], name: "index_agenda_items_on_agenda_schedule_id_and_start_at"
    t.index ["agenda_schedule_id"], name: "index_agenda_items_on_agenda_schedule_id"
    t.index ["cancelled_at"], name: "index_agenda_items_on_cancelled_at", where: "(cancelled_at IS NOT NULL)"
    t.index ["chore_id", "agenda_id"], name: "index_agenda_items_on_chore_id_and_agenda_id", unique: true
    t.index ["client_mutation_id"], name: "index_agenda_items_on_client_mutation_id", unique: true, where: "(client_mutation_id IS NOT NULL)"
    t.index ["completed_at"], name: "index_agenda_items_on_completed_at"
    t.index ["fired_at"], name: "index_agenda_items_on_fired_at", where: "(fired_at IS NOT NULL)"
    t.index ["notified_at"], name: "index_agenda_items_on_notified_at"
    t.index ["status"], name: "index_agenda_items_on_status"
  end

  create_table "agenda_notification_settings", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "agenda_id", null: false
    t.boolean "notify_task_oneoff", default: true, null: false
    t.boolean "notify_task_recurring", default: true, null: false
    t.boolean "notify_event_oneoff", default: true, null: false
    t.boolean "notify_event_recurring", default: true, null: false
    t.boolean "notify_invocation_oneoff", default: false, null: false
    t.boolean "notify_invocation_recurring", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "notify_answers", default: true, null: false
    t.index ["agenda_id"], name: "index_agenda_notification_settings_on_agenda_id"
    t.index ["user_id", "agenda_id"], name: "index_agenda_notification_settings_on_user_id_and_agenda_id", unique: true
    t.index ["user_id"], name: "index_agenda_notification_settings_on_user_id"
  end

  create_table "agenda_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.jsonb "hidden_agenda_ids", default: [], null: false
    t.jsonb "hide_completed", default: {}, null: false
    t.boolean "hide_tentative", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "hidden_schedule_ids", default: [], null: false
    t.jsonb "hidden_name_patterns", default: [], null: false
    t.jsonb "hidden_item_ids", default: [], null: false
    t.bigint "default_agenda_id"
    t.string "default_reminder_minutes", default: ["60"], null: false, array: true
    t.index ["user_id"], name: "index_agenda_preferences_on_user_id", unique: true
  end

  create_table "agenda_reminder_deliveries", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "occurrence_key", null: false
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_agenda_reminder_deliveries_on_created_at"
    t.index ["user_id", "occurrence_key"], name: "index_agenda_reminder_deliveries_on_user_id_and_occurrence_key", unique: true
  end

  create_table "agenda_reminders", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "agenda_item_id"
    t.bigint "agenda_schedule_id"
    t.string "minutes", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agenda_item_id"], name: "index_agenda_reminders_on_agenda_item_id"
    t.index ["agenda_schedule_id"], name: "index_agenda_reminders_on_agenda_schedule_id"
    t.index ["user_id", "agenda_item_id"], name: "index_agenda_reminders_on_user_id_and_agenda_item_id", unique: true
    t.index ["user_id", "agenda_schedule_id"], name: "index_agenda_reminders_on_user_id_and_agenda_schedule_id", unique: true
  end

  create_table "agenda_schedules", force: :cascade do |t|
    t.bigint "agenda_id", null: false
    t.string "name", null: false
    t.integer "kind", null: false
    t.time "start_time", null: false
    t.integer "duration_minutes"
    t.date "starts_on", null: false
    t.date "until_on"
    t.jsonb "recurrence", default: {}, null: false
    t.text "notes"
    t.string "location"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "color"
    t.text "invocation_expression"
    t.integer "occurrence_count"
    t.text "external_uid"
    t.text "external_etag"
    t.datetime "external_updated_at"
    t.boolean "all_day", default: false, null: false
    t.jsonb "metadata", default: {}, null: false
    t.integer "arrive_early_minutes", default: 0, null: false
    t.string "travel_nav_address"
    t.string "travel_by", default: "car", null: false
    t.index ["agenda_id", "external_uid"], name: "index_agenda_schedules_on_agenda_external_uid", unique: true, where: "(external_uid IS NOT NULL)"
    t.index ["agenda_id"], name: "index_agenda_schedules_on_agenda_id"
  end

  create_table "agenda_share_invites", force: :cascade do |t|
    t.bigint "agenda_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id"
    t.integer "permission", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agenda_id", "user_id"], name: "index_agenda_share_invites_on_agenda_id_and_user_id", unique: true
    t.index ["agenda_id"], name: "index_agenda_share_invites_on_agenda_id"
    t.index ["invited_by_id"], name: "index_agenda_share_invites_on_invited_by_id"
    t.index ["user_id"], name: "index_agenda_share_invites_on_user_id"
  end

  create_table "agenda_shares", force: :cascade do |t|
    t.bigint "agenda_id", null: false
    t.bigint "user_id", null: false
    t.integer "permission", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "becomes_owner", default: false, null: false
    t.string "testflight_state"
    t.string "testflight_note"
    t.index ["agenda_id", "user_id"], name: "index_agenda_shares_on_agenda_id_and_user_id", unique: true
    t.index ["agenda_id"], name: "index_agenda_shares_on_agenda_id"
    t.index ["user_id"], name: "index_agenda_shares_on_user_id"
  end

  create_table "agendas", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "parameterized_name", null: false
    t.string "color"
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "source", default: 0, null: false
    t.text "external_id"
    t.text "sync_token"
    t.datetime "synced_at"
    t.text "watch_channel_id"
    t.text "watch_resource_id"
    t.datetime "watch_expires_at"
    t.datetime "watch_failed_at"
    t.bigint "google_account_id"
    t.string "sync_reason"
    t.boolean "read_only", default: false, null: false
    t.string "chore_color"
    t.string "join_token"
    t.index ["google_account_id"], name: "index_agendas_on_google_account_id"
    t.index ["join_token"], name: "index_agendas_on_join_token", unique: true, where: "(join_token IS NOT NULL)"
    t.index ["user_id", "parameterized_name"], name: "index_agendas_on_user_id_and_parameterized_name", unique: true
    t.index ["user_id", "source", "google_account_id", "external_id"], name: "index_agendas_on_user_source_account_external", unique: true, where: "(source <> 0)"
    t.index ["user_id"], name: "index_agendas_on_user_id"
    t.index ["watch_channel_id"], name: "index_agendas_on_watch_channel_id", unique: true, where: "(watch_channel_id IS NOT NULL)"
    t.index ["watch_expires_at"], name: "index_agendas_on_watch_expires_at", where: "(watch_expires_at IS NOT NULL)"
  end

  create_table "anchor_occurrences", force: :cascade do |t|
    t.bigint "anchor_id", null: false
    t.datetime "occurs_at", null: false
    t.text "identifier"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["anchor_id", "identifier"], name: "index_anchor_occurrences_on_anchor_id_and_identifier", unique: true
    t.index ["anchor_id", "occurs_at"], name: "index_anchor_occurrences_on_anchor_id_and_occurs_at"
    t.index ["anchor_id"], name: "index_anchor_occurrences_on_anchor_id"
  end

  create_table "anchors", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "key", null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "key"], name: "index_anchors_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_anchors_on_user_id"
  end

  create_table "api_keys", force: :cascade do |t|
    t.bigint "user_id"
    t.text "name"
    t.text "key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_used_at", precision: nil
    t.boolean "enabled", default: true
    t.index ["user_id"], name: "index_api_keys_on_user_id"
  end

  create_table "app_device_submissions", force: :cascade do |t|
    t.bigint "app_device_id"
    t.bigint "user_id", null: false
    t.text "uuid", null: false
    t.text "kind", null: false
    t.text "key"
    t.text "text"
    t.jsonb "data", default: {}, null: false
    t.datetime "pressed_at"
    t.text "source"
    t.text "status", default: "received", null: false
    t.text "response"
    t.bigint "message_id"
    t.text "error"
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["app_device_id"], name: "index_app_device_submissions_on_app_device_id"
    t.index ["user_id", "kind", "created_at"], name: "idx_on_user_id_kind_created_at_215ae8d0f1"
    t.index ["user_id"], name: "index_app_device_submissions_on_user_id"
    t.index ["uuid"], name: "index_app_device_submissions_on_uuid", unique: true
  end

  create_table "app_devices", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "app", default: "familiar", null: false
    t.text "name"
    t.text "token_digest", null: false
    t.text "platform"
    t.text "model"
    t.text "os_version"
    t.text "app_version"
    t.text "timezone"
    t.text "apns_token"
    t.text "apns_environment"
    t.jsonb "push_to_start_tokens", default: {}, null: false
    t.text "widget_push_token"
    t.jsonb "features", default: [], null: false
    t.jsonb "preferences", default: {}, null: false
    t.datetime "last_seen_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "permissions", default: {}, null: false
    t.jsonb "sources", default: {}, null: false
    t.jsonb "waiting_on", default: [], null: false
    t.index ["apns_token"], name: "index_app_devices_on_apns_token"
    t.index ["token_digest"], name: "index_app_devices_on_token_digest", unique: true
    t.index ["user_id"], name: "index_app_devices_on_user_id"
  end

  create_table "app_live_activities", force: :cascade do |t|
    t.bigint "app_device_id", null: false
    t.text "activity_id", null: false
    t.text "kind", default: "timer", null: false
    t.text "ref_id"
    t.text "push_token"
    t.datetime "ended_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["activity_id"], name: "index_app_live_activities_on_activity_id", unique: true
    t.index ["app_device_id"], name: "index_app_live_activities_on_app_device_id"
    t.index ["kind", "ref_id"], name: "index_app_live_activities_on_kind_and_ref_id"
  end

  create_table "app_panels", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "key", null: false
    t.jsonb "content", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "key"], name: "index_app_panels_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_app_panels_on_user_id"
  end

  create_table "archetypes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.integer "kind", default: 0, null: false
    t.jsonb "definition", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_archetypes_on_user_and_name", unique: true
    t.index ["user_id"], name: "index_archetypes_on_user_id"
  end

  create_table "avatar_clothes", id: :serial, force: :cascade do |t|
    t.integer "avatar_id"
    t.string "gender"
    t.string "placement"
    t.string "garment"
    t.string "color"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["avatar_id"], name: "index_avatar_clothes_on_avatar_id"
  end

  create_table "avatars", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "location_x"
    t.integer "location_y"
    t.string "timestamp"
    t.integer "uuid", null: false
    t.boolean "from_session"
    t.index ["user_id"], name: "index_avatars_on_user_id"
  end

  create_table "background_processes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.integer "state", default: 0, null: false
    t.string "detail"
    t.integer "current"
    t.integer "total"
    t.jsonb "links", default: [], null: false
    t.string "source"
    t.datetime "started_at", null: false
    t.datetime "heartbeat_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "metadata", default: {}, null: false
    t.index ["user_id", "heartbeat_at"], name: "index_background_processes_on_user_id_and_heartbeat_at"
    t.index ["user_id", "key"], name: "index_background_processes_live_key", unique: true, where: "(finished_at IS NULL)"
    t.index ["user_id"], name: "index_background_processes_on_user_id"
  end

  create_table "bank_accounts", force: :cascade do |t|
    t.string "simplefin_id"
    t.string "conn_id"
    t.string "name", null: false
    t.string "currency", default: "USD", null: false
    t.integer "kind", default: 0, null: false
    t.bigint "balance_cents"
    t.bigint "available_balance_cents"
    t.datetime "balance_date"
    t.datetime "last_synced_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "friendly_name"
    t.string "last4"
    t.index ["last4"], name: "index_bank_accounts_on_last4"
    t.index ["simplefin_id"], name: "index_bank_accounts_on_simplefin_id", unique: true
  end

  create_table "bank_transactions", force: :cascade do |t|
    t.string "simplefin_id"
    t.bigint "bank_account_id"
    t.datetime "posted_at"
    t.datetime "transacted_at"
    t.bigint "amount_cents", null: false
    t.text "description"
    t.string "payee"
    t.text "memo"
    t.string "mcc"
    t.boolean "pending", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "action_event_id"
    t.decimal "amount_abs", null: false
    t.bigint "transfer_counterpart_id"
    t.datetime "occurred_at", null: false
    t.string "category"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "voided_at"
    t.string "upstream_id"
    t.index ["action_event_id"], name: "index_bank_transactions_on_action_event_id"
    t.index ["action_event_id"], name: "index_bank_transactions_on_claimed_action_event", unique: true, where: "(action_event_id IS NOT NULL)"
    t.index ["amount_abs"], name: "index_bank_transactions_on_amount_abs"
    t.index ["bank_account_id", "posted_at"], name: "index_bank_transactions_on_bank_account_id_and_posted_at"
    t.index ["bank_account_id"], name: "index_bank_transactions_on_bank_account_id"
    t.index ["category"], name: "index_bank_transactions_on_category"
    t.index ["metadata"], name: "index_bank_transactions_on_metadata", using: :gin
    t.index ["occurred_at"], name: "index_bank_transactions_on_occurred_at"
    t.index ["simplefin_id"], name: "index_bank_transactions_on_simplefin_id", unique: true
    t.index ["transfer_counterpart_id"], name: "index_bank_transactions_on_claimed_transfer", unique: true, where: "(transfer_counterpart_id IS NOT NULL)"
    t.index ["upstream_id"], name: "index_bank_transactions_on_upstream_id", unique: true, where: "(upstream_id IS NOT NULL)"
    t.index ["voided_at"], name: "index_bank_transactions_on_voided_at", where: "(voided_at IS NOT NULL)"
  end

  create_table "banned_ips", force: :cascade do |t|
    t.inet "ip"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "whitelisted", default: false
  end

  create_table "batches", id: :serial, force: :cascade do |t|
    t.string "text", limit: 255
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
  end

  create_table "bowler_sets", id: :serial, force: :cascade do |t|
    t.integer "bowler_id"
    t.integer "set_id"
    t.integer "handicap"
    t.integer "absent_score"
    t.integer "starting_avg"
    t.integer "ending_avg"
    t.integer "this_avg"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["bowler_id"], name: "index_bowler_sets_on_bowler_id"
    t.index ["set_id"], name: "index_bowler_sets_on_set_id"
  end

  create_table "bowlers", id: :serial, force: :cascade do |t|
    t.integer "league_id"
    t.integer "position"
    t.text "name"
    t.integer "total_pins"
    t.integer "total_games"
    t.integer "total_points"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "high_game"
    t.integer "high_series"
    t.integer "total_pins_offset"
    t.integer "total_games_offset"
    t.string "usbc_number"
    t.string "usbc_full_name"
    t.index ["league_id"], name: "index_bowlers_on_league_id"
  end

  create_table "bowling_frames", id: :serial, force: :cascade do |t|
    t.integer "bowling_game_id"
    t.integer "frame_num"
    t.integer "throw1"
    t.integer "throw2"
    t.integer "throw3"
    t.string "throw1_remaining"
    t.string "throw2_remaining"
    t.string "throw3_remaining"
    t.boolean "spare", default: false
    t.boolean "strike", default: false
    t.boolean "split", default: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "strike_point"
    t.index ["bowling_game_id"], name: "index_bowling_frames_on_bowling_game_id"
  end

  create_table "bowling_games", id: :serial, force: :cascade do |t|
    t.integer "bowler_id"
    t.integer "set_id"
    t.integer "position"
    t.integer "game_num"
    t.integer "score"
    t.integer "handicap"
    t.text "frames"
    t.boolean "card_point", default: false
    t.boolean "game_point", default: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "absent"
    t.jsonb "frame_details"
    t.boolean "completed", default: false
    t.index ["bowler_id"], name: "index_bowling_games_on_bowler_id"
    t.index ["set_id"], name: "index_bowling_games_on_set_id"
  end

  create_table "bowling_leagues", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.text "name"
    t.text "team_name"
    t.integer "games_per_series", default: 3
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.text "absent_calculation", default: "AVG - 10"
    t.integer "team_size", default: 4
    t.integer "hdcp_base", default: 210
    t.float "hdcp_factor", default: 0.95
    t.string "lanetalk_center_uuid"
    t.index ["user_id"], name: "index_bowling_leagues_on_user_id"
  end

  create_table "bowling_sets", id: :serial, force: :cascade do |t|
    t.integer "league_id"
    t.text "winner"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "lane_number"
    t.index ["league_id"], name: "index_bowling_sets_on_league_id"
  end

  create_table "box_images", force: :cascade do |t|
    t.text "box_key", null: false
    t.bigint "user_id", null: false
    t.text "caption"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["box_key"], name: "index_box_images_on_box_key"
    t.index ["user_id"], name: "index_box_images_on_user_id"
  end

  create_table "box_shares", force: :cascade do |t|
    t.text "box_key", null: false
    t.bigint "user_id"
    t.bigint "chore_household_id"
    t.integer "permission", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["box_key", "chore_household_id"], name: "index_box_shares_on_box_key_and_chore_household_id", unique: true, where: "(chore_household_id IS NOT NULL)"
    t.index ["box_key", "user_id"], name: "index_box_shares_on_box_key_and_user_id", unique: true, where: "(user_id IS NOT NULL)"
    t.index ["chore_household_id"], name: "index_box_shares_on_chore_household_id"
    t.index ["user_id"], name: "index_box_shares_on_user_id"
    t.check_constraint "num_nonnulls(user_id, chore_household_id) = 1", name: "box_shares_one_target"
  end

  create_table "boxes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "description"
    t.integer "sort_order", null: false
    t.jsonb "data", default: {}, null: false
    t.text "notes"
    t.boolean "empty", default: true, null: false
    t.jsonb "hierarchy_ids", default: [], null: false
    t.jsonb "hierarchy_data", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "param_key"
    t.text "hierarchy"
    t.text "parent_key"
    t.boolean "own_sharing", default: false, null: false
    t.bigint "viewer_ids", default: [], null: false, array: true
    t.bigint "editor_ids", default: [], null: false, array: true
    t.text "icon"
    t.index ["param_key"], name: "index_boxes_on_param_key", unique: true
    t.index ["parent_key"], name: "index_boxes_on_parent_key"
    t.index ["user_id"], name: "index_boxes_on_user_id"
    t.index ["viewer_ids"], name: "index_boxes_on_viewer_ids", using: :gin
  end

  create_table "cast_log_archives", id: :bigint, default: nil, force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "spell_id"
    t.integer "status"
    t.integer "auth_type"
    t.integer "auth_type_id"
    t.string "invoked_scope"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
  end

  create_table "cast_log_payloads", force: :cascade do |t|
    t.text "code"
    t.jsonb "input_data"
    t.jsonb "ctx"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "cast_logs", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "spell_id"
    t.integer "status", default: 0
    t.datetime "started_at", default: -> { "now()" }
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "auth_type"
    t.integer "auth_type_id"
    t.bigint "payload_id"
    t.string "invoked_scope"
    t.bigint "interaction_id"
    t.index ["interaction_id"], name: "index_cast_logs_on_interaction_id"
    t.index ["invoked_scope"], name: "index_cast_logs_on_invoked_scope"
    t.index ["spell_id", "started_at"], name: "index_cast_logs_on_spell_id_and_started_at", order: { started_at: :desc }
    t.index ["started_at"], name: "index_cast_logs_on_started_at"
    t.index ["user_id", "spell_id", "status", "started_at"], name: "index_cast_logs_on_compaction_candidates", order: { started_at: :desc }, where: "(payload_id IS NOT NULL)"
    t.index ["user_id", "started_at"], name: "index_cast_logs_on_user_id_and_started_at", order: { started_at: :desc }
  end

  create_table "chore_completions", force: :cascade do |t|
    t.bigint "chore_id", null: false
    t.bigint "user_id", null: false
    t.datetime "completed_at", null: false
    t.date "day_key", null: false
    t.integer "paid_pebbles", default: 0, null: false
    t.integer "base_pebbles", default: 0, null: false
    t.float "hot_multiplier", default: 1.0, null: false
    t.integer "achievement_bonus_pebbles", default: 0, null: false
    t.boolean "payout_skipped", default: false, null: false
    t.text "skipped_reason"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "note"
    t.float "streak_multiplier", default: 1.0, null: false
    t.boolean "anonymous", default: false, null: false
    t.string "client_mutation_id"
    t.bigint "parent_chore_id"
    t.bigint "recorded_by_user_id"
    t.boolean "occurrence_skipped", default: false, null: false
    t.index ["chore_id", "user_id", "day_key"], name: "index_chore_completions_on_chore_id_and_user_id_and_day_key"
    t.index ["chore_id"], name: "index_chore_completions_on_chore_id"
    t.index ["parent_chore_id"], name: "index_chore_completions_on_parent_chore_id"
    t.index ["recorded_by_user_id"], name: "index_chore_completions_on_recorded_by_user_id"
    t.index ["user_id", "client_mutation_id"], name: "index_chore_completions_on_user_and_mutation_id", unique: true, where: "(client_mutation_id IS NOT NULL)"
    t.index ["user_id", "completed_at"], name: "index_chore_completions_on_user_id_and_completed_at"
    t.index ["user_id", "day_key"], name: "index_chore_completions_on_user_id_and_day_key"
    t.index ["user_id"], name: "index_chore_completions_on_user_id"
  end

  create_table "chore_credit_buttons", force: :cascade do |t|
    t.bigint "chore_household_id", null: false
    t.bigint "created_by_user_id", null: false
    t.bigint "chore_id", null: false
    t.bigint "credit_user_id"
    t.text "label", null: false
    t.text "color"
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "tags", default: [], null: false, array: true
    t.index ["chore_household_id"], name: "index_chore_credit_buttons_on_chore_household_id"
    t.index ["chore_id"], name: "index_chore_credit_buttons_on_chore_id"
    t.index ["created_by_user_id"], name: "index_chore_credit_buttons_on_created_by_user_id"
    t.index ["credit_user_id"], name: "index_chore_credit_buttons_on_credit_user_id"
  end

  create_table "chore_dailies", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "chore_id", null: false
    t.integer "sort_order", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chore_id"], name: "index_chore_dailies_on_chore_id"
    t.index ["user_id", "chore_id"], name: "index_chore_dailies_on_user_id_and_chore_id", unique: true
    t.index ["user_id", "sort_order"], name: "index_chore_dailies_on_user_id_and_sort_order"
    t.index ["user_id"], name: "index_chore_dailies_on_user_id"
  end

  create_table "chore_goals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.text "image_url"
    t.text "link_url"
    t.datetime "achieved_at"
    t.datetime "archived_at"
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "kind", default: 0, null: false
    t.integer "scope_mode", default: 0, null: false
    t.integer "tracking_mode", default: 0, null: false
    t.integer "target_value", default: 0, null: false
    t.integer "baseline_value", default: 0, null: false
    t.integer "awarded_pebbles", default: 0, null: false
    t.text "description"
    t.jsonb "config", default: {}, null: false
    t.bigint "chore_id"
    t.index ["chore_id"], name: "index_chore_goals_on_chore_id"
    t.index ["user_id", "archived_at"], name: "index_chore_goals_on_user_id_and_archived_at"
    t.index ["user_id"], name: "index_chore_goals_on_user_id"
  end

  create_table "chore_hot_picks", force: :cascade do |t|
    t.date "day_key", null: false
    t.bigint "chore_id", null: false
    t.float "multiplier", default: 2.0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chore_id"], name: "index_chore_hot_picks_on_chore_id"
    t.index ["day_key", "chore_id"], name: "index_chore_hot_picks_on_day_key_and_chore_id", unique: true
  end

  create_table "chore_household_memberships", force: :cascade do |t|
    t.bigint "chore_household_id", null: false
    t.bigint "user_id", null: false
    t.integer "role", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chore_household_id", "user_id"], name: "index_chore_household_memberships_pair", unique: true
    t.index ["chore_household_id"], name: "index_chore_household_memberships_on_chore_household_id"
    t.index ["user_id"], name: "index_chore_household_memberships_on_user_id"
    t.index ["user_id"], name: "index_chore_household_memberships_unique_user", unique: true
  end

  create_table "chore_households", force: :cascade do |t|
    t.bigint "owner_user_id", null: false
    t.text "name", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "agenda_id"
    t.index ["agenda_id"], name: "index_chore_households_on_agenda_id"
    t.index ["owner_user_id"], name: "index_chore_households_on_owner_user_id"
  end

  create_table "chore_streak_bonuses", force: :cascade do |t|
    t.string "name", null: false
    t.integer "kind", default: 0, null: false
    t.jsonb "config", default: {}, null: false
    t.boolean "active", default: true, null: false
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "chore_id"
    t.bigint "chore_household_id", null: false
    t.index ["chore_household_id", "active"], name: "index_chore_streak_bonuses_on_chore_household_id_and_active"
    t.index ["chore_id"], name: "index_chore_streak_bonuses_on_chore_id"
  end

  create_table "chore_streaks", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "chore_id", null: false
    t.integer "current_streak", default: 0, null: false
    t.integer "longest_streak", default: 0, null: false
    t.date "last_completed_day"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chore_id"], name: "index_chore_streaks_on_chore_id"
    t.index ["user_id", "chore_id"], name: "index_chore_streaks_on_user_id_and_chore_id", unique: true
    t.index ["user_id"], name: "index_chore_streaks_on_user_id"
  end

  create_table "chore_transfers", force: :cascade do |t|
    t.bigint "from_user_id", null: false
    t.bigint "to_user_id", null: false
    t.integer "amount_pebbles", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["from_user_id"], name: "index_chore_transfers_on_from_user_id"
    t.index ["to_user_id"], name: "index_chore_transfers_on_to_user_id"
    t.check_constraint "amount_pebbles > 0", name: "chore_transfers_positive_amount"
    t.check_constraint "from_user_id <> to_user_id", name: "chore_transfers_distinct_endpoints"
  end

  create_table "chore_withdrawals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "amount_pebbles", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "created_at"], name: "index_chore_withdrawals_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_chore_withdrawals_on_user_id"
  end

  create_table "chores", force: :cascade do |t|
    t.bigint "created_by_user_id", null: false
    t.text "name", null: false
    t.text "short_name"
    t.text "icon"
    t.jsonb "aliases", default: [], null: false
    t.integer "reward_pebbles", default: 0, null: false
    t.integer "threshold_seconds"
    t.jsonb "recurrence"
    t.date "starts_on"
    t.boolean "one_off", default: false, null: false
    t.datetime "archived_at"
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "show_on_today_view", default: 1, null: false
    t.integer "sharing_mode", default: 0, null: false
    t.bigint "assigned_to_user_id"
    t.text "notes_template"
    t.bigint "chore_household_id", null: false
    t.integer "hot_eligibility", default: 0, null: false
    t.text "notes"
    t.datetime "marked_due_at"
    t.bigint "parent_chore_id"
    t.integer "target_count", default: 1, null: false
    t.integer "priority", default: 2, null: false
    t.date "dismissed_until"
    t.text "tags", default: [], null: false, array: true
    t.jsonb "who_did_it", default: {}, null: false
    t.integer "priority_bump"
    t.datetime "priority_bumped_at"
    t.integer "escalate_after_days"
    t.integer "escalate_to"
    t.integer "skip_if_done_within_days"
    t.boolean "show_on_agenda", default: false, null: false
    t.index ["archived_at"], name: "index_chores_on_archived_at"
    t.index ["assigned_to_user_id"], name: "index_chores_on_assigned_to_user_id"
    t.index ["chore_household_id", "archived_at"], name: "index_chores_on_chore_household_id_and_archived_at"
    t.index ["chore_household_id", "sort_order"], name: "index_chores_active_by_household_sort", where: "(archived_at IS NULL)"
    t.index ["chore_household_id", "sort_order"], name: "index_chores_on_chore_household_id_and_sort_order"
    t.index ["one_off"], name: "index_chores_on_one_off"
    t.index ["parent_chore_id"], name: "index_chores_on_parent_chore_id"
    t.index ["reward_pebbles"], name: "index_chores_on_reward_pebbles"
    t.index ["show_on_today_view"], name: "index_chores_on_show_on_today_view"
  end

  create_table "ciphers", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "value", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_ciphers_on_user_id_LOWER_name", unique: true
    t.index ["user_id"], name: "index_ciphers_on_user_id"
  end

  create_table "climbs", force: :cascade do |t|
    t.bigint "user_id"
    t.text "data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "timestamp", default: -> { "now()" }
    t.integer "total_pennies"
    t.jsonb "scores"
    t.index ["user_id"], name: "index_climbs_on_user_id"
  end

  create_table "companies", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "code", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_companies_on_user_and_name", unique: true
    t.index ["user_id", "code"], name: "index_companies_on_user_id_and_code", unique: true
    t.index ["user_id"], name: "index_companies_on_user_id"
  end

  create_table "contact_tags", force: :cascade do |t|
    t.bigint "contact_id", null: false
    t.bigint "tag_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_contact_tags_on_contact_id"
    t.index ["tag_id"], name: "index_contact_tags_on_tag_id"
  end

  create_table "contacts", force: :cascade do |t|
    t.bigint "user_id"
    t.text "name"
    t.text "address"
    t.text "phone"
    t.float "lat"
    t.float "lng"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "nickname"
    t.jsonb "raw"
    t.text "apple_contact_id"
    t.jsonb "data", default: {}
    t.bigint "friend_id"
    t.boolean "permit_relay", default: true
    t.text "email"
    t.text "notes"
    t.text "last_name"
    t.integer "birth_month"
    t.integer "birth_day"
    t.integer "birth_year"
    t.text "maiden_name"
    t.index ["friend_id"], name: "index_contacts_on_friend_id"
    t.index ["user_id"], name: "index_contacts_on_user_id"
  end

  create_table "conversation_actions", force: :cascade do |t|
    t.string "request_id", null: false
    t.integer "kind", default: 0, null: false
    t.integer "state", default: 0, null: false
    t.bigint "user_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "message_id"
    t.string "talent_name"
    t.jsonb "talent_input", default: {}, null: false
    t.jsonb "buttons", default: [], null: false
    t.boolean "multi_select", default: false, null: false
    t.jsonb "decision", default: {}, null: false
    t.datetime "expires_at"
    t.datetime "decided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_conversation_actions_on_conversation_id"
    t.index ["message_id"], name: "index_conversation_actions_on_message_id"
    t.index ["request_id"], name: "index_conversation_actions_on_request_id", unique: true
    t.index ["state", "expires_at"], name: "index_conversation_actions_on_state_and_expires_at"
    t.index ["user_id"], name: "index_conversation_actions_on_user_id"
  end

  create_table "conversations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name"
    t.integer "mode", default: 0, null: false
    t.boolean "archived", default: false, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "last_message_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "familiar_theme", default: "byte", null: false
    t.string "familiar_expression", default: "neutral", null: false
    t.datetime "familiar_sleep_until"
    t.text "lore"
    t.datetime "last_read_at"
    t.datetime "primary_at"
    t.datetime "familiar_compile_after"
    t.datetime "familiar_compiled_at"
    t.text "familiar_topic"
    t.datetime "familiar_topic_at"
    t.integer "machine", default: 0, null: false
    t.index ["familiar_compile_after"], name: "index_conversations_on_familiar_compile_after", where: "(familiar_compile_after IS NOT NULL)"
    t.index ["user_id", "archived", "last_message_at"], name: "index_conversations_on_user_bucket_activity"
    t.index ["user_id"], name: "index_conversations_on_one_primary_per_user", unique: true, where: "(primary_at IS NOT NULL)"
    t.index ["user_id"], name: "index_conversations_on_user_id"
  end

  create_table "crystals", force: :cascade do |t|
    t.bigint "user_id"
    t.jsonb "data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "key"
    t.index ["user_id", "key"], name: "index_crystals_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_crystals_on_user_id"
  end

  create_table "custom_charts", force: :cascade do |t|
    t.bigint "user_id"
    t.text "name"
    t.text "query"
    t.jsonb "config", default: {}, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_custom_charts_on_user_id"
  end

  create_table "data_storages", force: :cascade do |t|
    t.string "name"
    t.text "data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "device_login_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "token", null: false
    t.string "code", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.integer "attempts", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token"], name: "index_device_login_tokens_on_token", unique: true
    t.index ["user_id"], name: "index_device_login_tokens_on_user_id"
  end

  create_table "emails", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "direction", null: false
    t.jsonb "inbound_mailboxes", default: [], null: false
    t.jsonb "outbound_mailboxes", default: [], null: false
    t.text "subject", null: false
    t.text "blurb", null: false
    t.boolean "has_attachments", default: false, null: false
    t.datetime "timestamp", null: false
    t.datetime "read_at"
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "mail_id", null: false
    t.jsonb "job_triage", default: {}, null: false
    t.text "tags", default: [], null: false, array: true
    t.index ["mail_id", "timestamp"], name: "index_emails_on_mail_id_and_timestamp"
    t.index ["tags"], name: "index_emails_on_tags", using: :gin
    t.index ["user_id", "timestamp"], name: "index_emails_on_job_mail", where: "((job_triage ->> 'job'::text) = 'true'::text)"
    t.index ["user_id"], name: "index_emails_on_user_id"
  end

  create_table "error_reports", force: :cascade do |t|
    t.text "section", null: false
    t.text "error_class"
    t.text "message"
    t.text "backtrace"
    t.text "fingerprint", null: false
    t.text "channel"
    t.bigint "user_id"
    t.jsonb "extra", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "layer", default: "backend", null: false
    t.text "tag"
    t.text "environment"
    t.text "release"
    t.index ["created_at"], name: "index_error_reports_on_created_at"
    t.index ["fingerprint", "created_at"], name: "index_error_reports_on_fingerprint_and_created_at"
    t.index ["layer"], name: "index_error_reports_on_layer"
    t.index ["tag"], name: "index_error_reports_on_tag"
    t.index ["user_id"], name: "index_error_reports_on_user_id"
  end

  create_table "error_statuses", force: :cascade do |t|
    t.text "fingerprint", null: false
    t.integer "status", null: false
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["fingerprint"], name: "index_error_statuses_on_fingerprint", unique: true
    t.index ["user_id"], name: "index_error_statuses_on_user_id"
  end

  create_table "familiar_activities", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.text "talent_name", null: false
    t.jsonb "payload", default: {}, null: false
    t.boolean "ok", default: true, null: false
    t.text "error_message"
    t.text "receipt"
    t.jsonb "reverts", default: [], null: false
    t.datetime "dispelled_at"
    t.text "dispel_note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "interaction_id"
    t.index ["conversation_id"], name: "index_familiar_activities_on_conversation_id"
    t.index ["interaction_id"], name: "index_familiar_activities_on_interaction_id"
    t.index ["user_id", "created_at"], name: "index_familiar_activities_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_familiar_activities_on_user_id"
  end

  create_table "familiar_idea_notes", force: :cascade do |t|
    t.bigint "familiar_idea_id", null: false
    t.text "body", null: false
    t.integer "source", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["familiar_idea_id"], name: "index_familiar_idea_notes_on_familiar_idea_id"
  end

  create_table "familiar_ideas", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "category"
    t.text "body", null: false
    t.text "summary"
    t.integer "status", default: 0, null: false
    t.datetime "surfaced_at"
    t.datetime "remind_after"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_touched_at"
    t.index ["last_touched_at"], name: "index_familiar_ideas_on_last_touched_at"
    t.index ["user_id", "status"], name: "index_familiar_ideas_on_user_id_and_status"
    t.index ["user_id"], name: "index_familiar_ideas_on_user_id"
  end

  create_table "familiar_relays", force: :cascade do |t|
    t.bigint "from_user_id", null: false
    t.bigint "to_user_id", null: false
    t.bigint "from_conversation_id"
    t.bigint "to_conversation_id"
    t.bigint "to_conversation_action_id"
    t.integer "kind", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.text "body", null: false
    t.jsonb "options", default: [], null: false
    t.jsonb "answer"
    t.datetime "delivered_at"
    t.datetime "answered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["from_conversation_id"], name: "index_familiar_relays_on_from_conversation_id"
    t.index ["from_user_id"], name: "index_familiar_relays_on_from_user_id"
    t.index ["to_conversation_action_id"], name: "index_familiar_relays_on_to_conversation_action_id"
    t.index ["to_conversation_id"], name: "index_familiar_relays_on_to_conversation_id"
    t.index ["to_user_id", "status"], name: "index_familiar_relays_on_to_user_id_and_status"
    t.index ["to_user_id"], name: "index_familiar_relays_on_to_user_id"
  end

  create_table "familiar_reminders", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id", null: false
    t.string "kind", default: "reminder", null: false
    t.text "body", null: false
    t.datetime "fire_at"
    t.datetime "fired_at"
    t.datetime "cancelled_at"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "recurrence"
    t.datetime "last_fired_at"
    t.bigint "notify_user_id"
    t.jsonb "condition"
    t.jsonb "action"
    t.text "anchor"
    t.string "plan_id"
    t.index ["conversation_id"], name: "index_familiar_reminders_on_conversation_id"
    t.index ["fire_at"], name: "idx_familiar_reminders_pending", where: "((fired_at IS NULL) AND (cancelled_at IS NULL))"
    t.index ["notify_user_id"], name: "index_familiar_reminders_on_notify_user_id"
    t.index ["user_id", "plan_id"], name: "index_familiar_reminders_on_user_id_and_plan_id"
    t.index ["user_id"], name: "index_familiar_reminders_on_user_id"
  end

  create_table "familiar_usages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.bigint "message_id"
    t.integer "kind", default: 0, null: false
    t.string "model", null: false
    t.integer "input_tokens", default: 0, null: false
    t.integer "cached_input_tokens", default: 0, null: false
    t.integer "output_tokens", default: 0, null: false
    t.integer "reasoning_tokens", default: 0, null: false
    t.bigint "cost_micros", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "env", default: 0, null: false
    t.string "origin_uid"
    t.index ["conversation_id"], name: "index_familiar_usages_on_conversation_id"
    t.index ["env", "created_at"], name: "index_familiar_usages_on_env_and_created_at"
    t.index ["message_id"], name: "index_familiar_usages_on_message_id"
    t.index ["origin_uid"], name: "index_familiar_usages_on_origin_uid", unique: true
    t.index ["user_id", "created_at"], name: "index_familiar_usages_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_familiar_usages_on_user_id"
  end

  create_table "feature_builds", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.bigint "message_id"
    t.string "title", null: false
    t.text "request", null: false
    t.integer "status", default: 0, null: false
    t.string "branch"
    t.string "session_id"
    t.string "rc_url"
    t.integer "pr_number"
    t.string "pr_url"
    t.text "error"
    t.jsonb "feedback", default: [], null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "feature_request_id"
    t.datetime "planned_at"
    t.text "question"
    t.datetime "asked_at"
    t.text "closed_reason"
    t.integer "queue_position"
    t.datetime "approved_at"
    t.datetime "landing_at"
    t.boolean "held", default: false, null: false
    t.string "merge_sha"
    t.datetime "deployed_at"
    t.integer "kind", default: 0, null: false
    t.bigint "parent_id"
    t.boolean "closed_itself", default: false, null: false
    t.string "repo", default: "Rockster160/Portfolio", null: false
    t.datetime "pulled_at"
    t.boolean "setup_after_merge", default: false, null: false
    t.index ["conversation_id"], name: "index_feature_builds_on_conversation_id"
    t.index ["feature_request_id"], name: "index_feature_builds_on_feature_request_id"
    t.index ["message_id"], name: "index_feature_builds_on_message_id"
    t.index ["parent_id"], name: "index_feature_builds_on_parent_id"
    t.index ["pr_number"], name: "index_feature_builds_on_pr_number"
    t.index ["user_id"], name: "index_feature_builds_on_user_id"
  end

  create_table "feature_requests", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.bigint "message_id"
    t.string "title", null: false
    t.text "body", null: false
    t.integer "status", default: 0, null: false
    t.datetime "seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_feature_requests_on_conversation_id"
    t.index ["message_id"], name: "index_feature_requests_on_message_id"
    t.index ["status", "created_at"], name: "index_feature_requests_on_status_and_created_at"
    t.index ["user_id"], name: "index_feature_requests_on_user_id"
  end

  create_table "feature_roles", force: :cascade do |t|
    t.string "name", null: false
    t.jsonb "flags", default: [], null: false
    t.integer "given_to", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "flash_cards", id: :serial, force: :cascade do |t|
    t.integer "batch_id"
    t.string "title", limit: 255
    t.text "body"
    t.integer "pin"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
  end

  create_table "folder_tags", force: :cascade do |t|
    t.bigint "folder_id"
    t.bigint "tag_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["folder_id"], name: "index_folder_tags_on_folder_id"
    t.index ["tag_id"], name: "index_folder_tags_on_tag_id"
  end

  create_table "folders", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "folder_id"
    t.text "name"
    t.text "parameterized_name"
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["folder_id"], name: "index_folders_on_folder_id"
    t.index ["parameterized_name"], name: "index_folders_on_parameterized_name"
    t.index ["user_id"], name: "index_folders_on_user_id"
  end

  create_table "game_plays", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "game_template_id"
    t.bigint "action_event_id"
    t.text "name", null: false
    t.jsonb "settings", default: {}, null: false
    t.jsonb "players", default: [], null: false
    t.datetime "started_at"
    t.datetime "ended_at"
    t.integer "duration_minutes"
    t.integer "dice_mode", default: 0, null: false
    t.integer "current_player_index", default: 0, null: false
    t.jsonb "final_scores", default: {}, null: false
    t.jsonb "winner_names", default: [], null: false
    t.integer "status", default: 0, null: false
    t.uuid "client_uuid", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "phase_state", default: {}, null: false
    t.datetime "setup_started_at"
    t.index ["action_event_id"], name: "index_game_plays_on_action_event_id"
    t.index ["client_uuid"], name: "index_game_plays_on_client_uuid", unique: true
    t.index ["game_template_id"], name: "index_game_plays_on_game_template_id"
    t.index ["user_id", "status"], name: "index_game_plays_on_user_id_and_status"
    t.index ["user_id"], name: "index_game_plays_on_user_id"
  end

  create_table "game_rolls", force: :cascade do |t|
    t.bigint "game_play_id", null: false
    t.text "player_name", null: false
    t.integer "player_index", null: false
    t.integer "value", null: false
    t.text "dice", null: false
    t.jsonb "faces"
    t.integer "source", default: 0, null: false
    t.datetime "rolled_at", null: false
    t.uuid "client_uuid", null: false
    t.datetime "voided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["client_uuid"], name: "index_game_rolls_on_client_uuid", unique: true
    t.index ["game_play_id", "rolled_at"], name: "index_game_rolls_on_game_play_id_and_rolled_at"
    t.index ["game_play_id"], name: "index_game_rolls_on_game_play_id"
  end

  create_table "game_score_entries", force: :cascade do |t|
    t.bigint "game_play_id", null: false
    t.text "player_name", null: false
    t.integer "delta", null: false
    t.datetime "entered_at", null: false
    t.uuid "client_uuid", null: false
    t.datetime "voided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["client_uuid"], name: "index_game_score_entries_on_client_uuid", unique: true
    t.index ["game_play_id", "entered_at"], name: "index_game_score_entries_on_game_play_id_and_entered_at"
    t.index ["game_play_id"], name: "index_game_score_entries_on_game_play_id"
  end

  create_table "game_templates", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "dice"
    t.integer "scoring", default: 0, null: false
    t.integer "win", default: 0, null: false
    t.boolean "auto_advance", default: true, null: false
    t.jsonb "score_presets", default: [], null: false
    t.jsonb "aliases", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "phases", default: [], null: false
    t.integer "first_player", default: 0, null: false
    t.text "setup_notes"
    t.text "order_notes"
    t.text "short_key", null: false
    t.text "tags", default: [], null: false, array: true
    t.index ["short_key"], name: "index_game_templates_on_short_key", unique: true
    t.index ["user_id", "name"], name: "index_game_templates_on_user_id_and_name", unique: true
    t.index ["user_id"], name: "index_game_templates_on_user_id"
  end

  create_table "google_accounts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "email", null: false
    t.text "access_token"
    t.text "refresh_token"
    t.text "id_token"
    t.datetime "tokens_refreshed_at"
    t.datetime "reauth_required_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "disconnected_at"
    t.index ["user_id", "email"], name: "index_google_accounts_on_user_id_and_email", unique: true
    t.index ["user_id"], name: "index_google_accounts_on_user_id"
  end

  create_table "handoffs", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "feature_build_id"
    t.string "name", null: false
    t.string "title", null: false
    t.string "sha", null: false
    t.string "host"
    t.jsonb "paths", default: [], null: false
    t.datetime "taken_at"
    t.datetime "shipped_at"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["feature_build_id"], name: "index_handoffs_on_feature_build_id"
    t.index ["name"], name: "index_handoffs_on_name", unique: true
    t.index ["user_id"], name: "index_handoffs_on_user_id"
  end

  create_table "hearth_spell_buttons", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "spell_id", null: false
    t.text "label", null: false
    t.text "icon"
    t.text "color"
    t.text "tags", default: [], null: false, array: true
    t.integer "sort_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["spell_id"], name: "index_hearth_spell_buttons_on_spell_id"
    t.index ["user_id"], name: "index_hearth_spell_buttons_on_user_id"
  end

  create_table "household_glossary_terms", force: :cascade do |t|
    t.bigint "chore_household_id"
    t.text "term", null: false
    t.text "meaning", null: false
    t.jsonb "aliases", default: [], null: false
    t.integer "kind"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "chore_household_id, lower(term)", name: "index_glossary_terms_on_household_and_lower_term", unique: true
    t.index ["chore_household_id"], name: "index_household_glossary_terms_on_chore_household_id"
  end

  create_table "household_icons", force: :cascade do |t|
    t.bigint "chore_household_id", null: false
    t.bigint "uploaded_by_user_id", null: false
    t.text "name", null: false
    t.text "keywords", default: "", null: false
    t.text "image_data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chore_household_id", "name"], name: "index_household_icons_on_chore_household_id_and_name", unique: true
    t.index ["chore_household_id"], name: "index_household_icons_on_chore_household_id"
    t.index ["uploaded_by_user_id"], name: "index_household_icons_on_uploaded_by_user_id"
  end

  create_table "image_descriptions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "blob_id", null: false
    t.bigint "message_id"
    t.string "box_key"
    t.text "body", null: false
    t.jsonb "tags", default: [], null: false
    t.datetime "taken_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blob_id"], name: "index_image_descriptions_on_blob_id", unique: true
    t.index ["message_id"], name: "index_image_descriptions_on_message_id"
    t.index ["tags"], name: "index_image_descriptions_on_tags", using: :gin
    t.index ["user_id", "taken_at"], name: "index_image_descriptions_on_user_id_and_taken_at"
    t.index ["user_id"], name: "index_image_descriptions_on_user_id"
  end

  create_table "instances", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "archetype_id", null: false
    t.text "name", null: false
    t.jsonb "definition", default: {}, null: false
    t.jsonb "data", default: {}, null: false
    t.text "reads_instances", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_instances_on_user_and_name", unique: true
    t.index ["archetype_id"], name: "index_instances_on_archetype_id"
    t.index ["reads_instances"], name: "index_instances_on_reads_instances", using: :gin
    t.index ["user_id"], name: "index_instances_on_user_id"
  end

  create_table "interaction_effects", force: :cascade do |t|
    t.bigint "interaction_id", null: false
    t.integer "kind", null: false
    t.text "target_type", null: false
    t.text "target_id"
    t.integer "op", null: false
    t.jsonb "before"
    t.jsonb "after"
    t.text "label"
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_interaction_effects_on_created_at"
    t.index ["interaction_id"], name: "index_interaction_effects_on_interaction_id"
    t.index ["target_type", "target_id"], name: "index_interaction_effects_on_target_type_and_target_id"
  end

  create_table "interactions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "parent_id"
    t.bigint "reverts_id"
    t.bigint "dispel_id"
    t.integer "source", null: false
    t.integer "kind", null: false
    t.text "label"
    t.datetime "dispelled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_interactions_on_created_at"
    t.index ["parent_id"], name: "index_interactions_on_parent_id"
    t.index ["reverts_id"], name: "index_interactions_on_reverts_id"
    t.index ["user_id", "kind", "created_at"], name: "index_interactions_on_user_id_and_kind_and_created_at"
  end

  create_table "interview_preps", force: :cascade do |t|
    t.bigint "job_application_id", null: false
    t.bigint "agenda_item_id"
    t.bigint "message_id"
    t.string "title"
    t.text "body"
    t.string "kind"
    t.datetime "interview_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agenda_item_id"], name: "index_interview_preps_on_agenda_item_id"
    t.index ["job_application_id"], name: "index_interview_preps_on_job_application_id"
    t.index ["message_id"], name: "index_interview_preps_on_message_id"
  end

  create_table "invocation_shapes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "scope", null: false
    t.jsonb "keys", default: [], null: false
    t.jsonb "sample", default: {}, null: false
    t.integer "seen_count", default: 0, null: false
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "observed_values", default: {}, null: false
    t.index ["user_id", "scope"], name: "index_invocation_shapes_on_user_id_and_scope", unique: true
  end

  create_table "invoices", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "number", null: false
    t.date "issued_on", null: false
    t.date "due_on"
    t.text "sender"
    t.text "recipient"
    t.jsonb "items", default: [], null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "company_id", null: false
    t.index ["company_id"], name: "index_invoices_on_company_id"
    t.index ["user_id"], name: "index_invoices_on_user_id"
  end

  create_table "ip_visits", force: :cascade do |t|
    t.string "ip_address", null: false
    t.integer "visit_count", default: 0, null: false
    t.datetime "first_seen_at"
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ip_address"], name: "index_ip_visits_on_ip_address", unique: true
    t.index ["visit_count", "last_seen_at"], name: "index_ip_visits_on_visit_count_and_last_seen_at"
  end

  create_table "job_applications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "company", null: false
    t.string "role"
    t.integer "status", default: 0, null: false
    t.string "color", null: false
    t.text "logo"
    t.string "source"
    t.string "url"
    t.datetime "last_activity_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "jobhunt_job_id"
    t.string "location"
    t.string "pay"
    t.jsonb "rubric", default: [], null: false
    t.jsonb "known_as", default: [], null: false
    t.index ["user_id", "last_activity_at"], name: "index_job_applications_on_user_id_and_last_activity_at"
    t.index ["user_id", "status"], name: "index_job_applications_on_user_id_and_status"
    t.index ["user_id"], name: "index_job_applications_on_user_id"
  end

  create_table "job_notes", force: :cascade do |t|
    t.bigint "job_application_id", null: false
    t.text "body"
    t.integer "tag", default: 0, null: false
    t.datetime "occurred_at", null: false
    t.string "source"
    t.string "url"
    t.string "spoke_to"
    t.integer "duration_minutes"
    t.datetime "follow_up_at"
    t.bigint "agenda_item_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "summary"
    t.integer "did_well"
    t.integer "liked_them"
    t.text "clean_body"
    t.datetime "cleaned_at"
    t.index ["agenda_item_id"], name: "index_job_notes_on_agenda_item_id"
    t.index ["job_application_id", "occurred_at"], name: "index_job_notes_on_job_application_id_and_occurred_at"
    t.index ["job_application_id"], name: "index_job_notes_on_job_application_id"
  end

  create_table "job_transcripts", force: :cascade do |t|
    t.bigint "job_application_id"
    t.bigint "job_note_id"
    t.string "title"
    t.datetime "occurred_at"
    t.jsonb "speakers", default: {}, null: false
    t.jsonb "turns", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "tidied_at"
    t.jsonb "debrief", default: {}, null: false
    t.datetime "debriefed_at"
    t.bigint "user_id"
    t.jsonb "source", default: {}, null: false
    t.datetime "cleaned_at"
    t.datetime "announced_at"
    t.index ["job_application_id"], name: "index_job_transcripts_on_job_application_id"
    t.index ["job_note_id"], name: "index_job_transcripts_on_job_note_id"
    t.index ["user_id"], name: "index_job_transcripts_on_user_id"
  end

  create_table "lines", id: :serial, force: :cascade do |t|
    t.integer "flash_card_id"
    t.string "text", limit: 255
    t.boolean "center"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
  end

  create_table "list_builders", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "list_id", null: false
    t.text "name", null: false
    t.text "parameterized_name", null: false
    t.jsonb "items", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "icon"
    t.string "icon_color"
    t.binary "icon_png"
    t.index ["list_id"], name: "index_list_builders_on_list_id"
    t.index ["user_id", "name"], name: "index_list_builders_on_user_id_and_name", unique: true
    t.index ["user_id", "parameterized_name"], name: "index_list_builders_on_user_id_and_parameterized_name", unique: true
  end

  create_table "list_changes", force: :cascade do |t|
    t.uuid "uuid", null: false
    t.bigint "user_id", null: false
    t.integer "list_id", null: false
    t.integer "list_item_id"
    t.text "kind", null: false
    t.jsonb "payload", default: {}, null: false
    t.datetime "pressed_at"
    t.text "result", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["list_id"], name: "index_list_changes_on_list_id"
    t.index ["list_item_id"], name: "index_list_changes_on_list_item_id"
    t.index ["user_id"], name: "index_list_changes_on_user_id"
    t.index ["uuid"], name: "index_list_changes_on_uuid", unique: true
  end

  create_table "list_items", id: :serial, force: :cascade do |t|
    t.text "name"
    t.integer "list_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "sort_order"
    t.text "formatted_name"
    t.datetime "deleted_at", precision: nil
    t.boolean "important", default: false
    t.boolean "permanent", default: false
    t.string "category"
    t.integer "amount"
    t.bigint "section_id"
    t.uuid "client_id"
    t.datetime "checked_at"
    t.index ["deleted_at"], name: "index_list_items_on_deleted_at"
    t.index ["list_id", "client_id"], name: "index_list_items_on_list_id_and_client_id", unique: true, where: "(client_id IS NOT NULL)"
    t.index ["list_id"], name: "index_list_items_on_list_id"
    t.index ["section_id"], name: "index_list_items_on_section_id"
  end

  create_table "lists", id: :serial, force: :cascade do |t|
    t.string "name", limit: 255
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.text "description"
    t.boolean "important", default: false
    t.boolean "show_deleted"
    t.text "parameterized_name"
    t.string "icon"
    t.string "icon_color"
    t.binary "icon_png"
    t.bigint "version", default: 0, null: false
  end

  create_table "locations", id: :serial, force: :cascade do |t|
    t.string "ip"
    t.string "country_code"
    t.string "country_name"
    t.string "region_code"
    t.string "region_name"
    t.string "city"
    t.string "zip_code"
    t.string "time_zone"
    t.float "latitude"
    t.float "longitude"
    t.string "metro_code"
  end

  create_table "log_trackers", force: :cascade do |t|
    t.string "user_agent"
    t.string "ip_address"
    t.string "http_method"
    t.string "url"
    t.string "params"
    t.integer "user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "ip_count"
    t.integer "location_id"
    t.text "headers"
    t.text "body"
    t.index ["created_at"], name: "index_log_trackers_on_created_at"
    t.index ["ip_address"], name: "index_log_trackers_on_ip_address"
    t.index ["user_id"], name: "index_log_trackers_on_user_id"
  end

  create_table "lookouts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id", null: false
    t.text "body", null: false
    t.string "kind", default: "prompt", null: false
    t.string "invoked_scope", null: false
    t.jsonb "match", default: {}, null: false
    t.boolean "one_shot", default: true, null: false
    t.datetime "fired_at"
    t.datetime "last_fired_at"
    t.datetime "cancelled_at"
    t.datetime "expires_at"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "notify_user_id"
    t.string "attunement"
    t.jsonb "condition"
    t.string "plan_id"
    t.index ["conversation_id"], name: "index_lookouts_on_conversation_id"
    t.index ["notify_user_id"], name: "index_lookouts_on_notify_user_id"
    t.index ["user_id", "invoked_scope"], name: "index_lookouts_on_user_id_and_invoked_scope"
    t.index ["user_id", "plan_id"], name: "index_lookouts_on_user_id_and_plan_id"
    t.index ["user_id"], name: "index_lookouts_on_user_id"
  end

  create_table "lore", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "content", null: false
    t.integer "priority", default: 0, null: false
    t.jsonb "tags", default: [], null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "expires_at"
    t.datetime "last_used_at"
    t.integer "kind", default: 0, null: false
    t.integer "severity", default: 0, null: false
    t.text "summary"
    t.integer "status", default: 0, null: false
    t.integer "category"
    t.datetime "relevant_at"
    t.datetime "check_in_at"
    t.datetime "checked_in_at"
    t.datetime "surfaced_at"
    t.datetime "last_touched_at"
    t.bigint "source_message_id"
    t.index ["check_in_at"], name: "index_lore_on_check_in_at", where: "(check_in_at IS NOT NULL)"
    t.index ["source_message_id"], name: "index_lore_on_source_message_id"
    t.index ["tags"], name: "index_lore_on_tags", using: :gin
    t.index ["user_id", "created_at"], name: "index_lore_on_user_id_and_created_at"
    t.index ["user_id", "expires_at"], name: "index_lore_on_user_id_and_expires_at"
    t.index ["user_id", "kind"], name: "index_lore_on_user_id_and_kind"
    t.index ["user_id", "status"], name: "index_lore_on_user_id_and_status"
    t.index ["user_id"], name: "index_lore_on_user_id"
  end

  create_table "lore_notes", force: :cascade do |t|
    t.bigint "lore_id", null: false
    t.text "body", null: false
    t.integer "source", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["lore_id"], name: "index_lore_notes_on_lore_id"
  end

  create_table "mail_deliveries", force: :cascade do |t|
    t.bigint "user_id"
    t.string "record_type"
    t.bigint "record_id"
    t.string "kind", null: false
    t.integer "state", default: 0, null: false
    t.string "from_address"
    t.string "to_addresses", default: [], null: false, array: true
    t.string "cc_addresses", default: [], null: false, array: true
    t.string "bcc_addresses", default: [], null: false, array: true
    t.string "subject"
    t.string "message_id"
    t.string "ses_message_id"
    t.text "smtp_reply"
    t.string "error_class"
    t.text "error_message"
    t.jsonb "recipients", default: {}, null: false
    t.jsonb "events", default: [], null: false
    t.boolean "body_kept", default: true, null: false
    t.datetime "sent_at"
    t.datetime "delivered_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_mail_deliveries_on_created_at"
    t.index ["message_id"], name: "index_mail_deliveries_on_message_id"
    t.index ["record_type", "record_id"], name: "index_mail_deliveries_on_record"
    t.index ["ses_message_id"], name: "index_mail_deliveries_on_ses_message_id", unique: true
    t.index ["state", "created_at"], name: "index_mail_deliveries_on_state_and_created_at"
    t.index ["user_id"], name: "index_mail_deliveries_on_user_id"
  end

  create_table "meal_builders", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "parameterized_name", null: false
    t.jsonb "items", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "icon"
    t.string "icon_color"
    t.binary "icon_png"
    t.index ["user_id", "name"], name: "index_meal_builders_on_user_id_and_name", unique: true
    t.index ["user_id", "parameterized_name"], name: "index_meal_builders_on_user_id_and_parameterized_name", unique: true
  end

  create_table "menu_dishes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.string "course", default: "entree", null: false
    t.text "meals", default: [], null: false, array: true
    t.integer "effort", default: 2, null: false
    t.jsonb "side_groups", default: [], null: false
    t.integer "recipe_id"
    t.bigint "meal_builder_id"
    t.text "meal_item"
    t.text "ingredients"
    t.integer "sort_order", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["meal_builder_id"], name: "index_menu_dishes_on_meal_builder_id"
    t.index ["recipe_id"], name: "index_menu_dishes_on_recipe_id"
    t.index ["user_id"], name: "index_menu_dishes_on_user_id"
  end

  create_table "menu_ingredients", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.string "assume", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_menu_ingredients_on_user_id_LOWER_name", unique: true
  end

  create_table "menu_meals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "date", null: false
    t.string "meal", null: false
    t.bigint "dish_id"
    t.integer "side_ids", default: [], null: false, array: true
    t.integer "energy"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dish_id"], name: "index_menu_meals_on_dish_id"
    t.index ["user_id", "date", "meal"], name: "index_menu_meals_on_user_id_and_date_and_meal", unique: true
  end

  create_table "message_shares", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id", "message_id"], name: "index_message_shares_on_conversation_id_and_message_id"
    t.index ["conversation_id"], name: "index_message_shares_on_conversation_id"
    t.index ["message_id", "conversation_id"], name: "index_message_shares_on_message_and_conversation", unique: true
    t.index ["message_id"], name: "index_message_shares_on_message_id"
    t.index ["user_id"], name: "index_message_shares_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "direction", default: 0, null: false
    t.integer "state", default: 0, null: false
    t.text "body"
    t.string "external_ref"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "conversation_id", null: false
    t.index "conversation_id, ((metadata ->> 'local_id'::text))", name: "index_messages_on_conversation_and_local_id", unique: true, where: "((metadata ->> 'local_id'::text) IS NOT NULL)"
    t.index ["conversation_id"], name: "index_messages_on_conversation_id"
    t.index ["external_ref"], name: "index_messages_on_external_ref"
    t.index ["user_id", "created_at"], name: "index_messages_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_messages_on_user_id"
  end

  create_table "model_prints", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.string "name", null: false
    t.integer "timing", default: 0, null: false
    t.integer "copies", default: 1, null: false
    t.jsonb "settings", default: {}, null: false
    t.integer "status", default: 0, null: false
    t.string "path"
    t.integer "seconds"
    t.string "queue_item"
    t.string "error"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_model_prints_on_conversation_id"
    t.index ["status"], name: "index_model_prints_on_status"
    t.index ["user_id"], name: "index_model_prints_on_user_id"
  end

  create_table "money_buckets", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.text "bucket_json"
    t.index ["user_id"], name: "index_money_buckets_on_user_id"
  end

  create_table "monster_skills", id: :serial, force: :cascade do |t|
    t.integer "monster_id"
    t.string "name"
    t.text "description"
    t.string "muliplier_formula"
    t.integer "sort_order"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["monster_id"], name: "index_monster_skills_on_monster_id"
  end

  create_table "monsters", id: :serial, force: :cascade do |t|
    t.string "name"
    t.string "url"
    t.string "image_url"
    t.integer "stars"
    t.integer "element"
    t.integer "archetype"
    t.integer "health"
    t.integer "attack"
    t.integer "defense"
    t.integer "speed"
    t.integer "crit_rate"
    t.integer "crit_damage"
    t.integer "resistance"
    t.integer "accuracy"
    t.datetime "last_updated", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.bigint "resource_owner_id", null: false
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.bigint "resource_owner_id"
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "omens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "message_id"
    t.text "key", null: false
    t.integer "status", default: 0, null: false
    t.text "body", null: false
    t.text "resolution"
    t.integer "raised_count", default: 1, null: false
    t.datetime "raised_at", null: false
    t.datetime "last_raised_at", null: false
    t.datetime "resolved_at"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_omens_on_conversation_id"
    t.index ["message_id"], name: "index_omens_on_message_id"
    t.index ["user_id", "key"], name: "index_omens_on_one_open_per_key", unique: true, where: "(status = 0)"
    t.index ["user_id", "status", "last_raised_at"], name: "index_omens_on_user_id_and_status_and_last_raised_at"
    t.index ["user_id"], name: "index_omens_on_user_id"
  end

  create_table "once_keys", force: :cascade do |t|
    t.text "key", null: false
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_once_keys_on_key", unique: true
  end

  create_table "oracles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", null: false
    t.text "instructions", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, lower(name)", name: "index_oracles_on_user_id_LOWER_name", unique: true
    t.index ["user_id"], name: "index_oracles_on_user_id"
  end

  create_table "page_tags", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.bigint "tag_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["page_id"], name: "index_page_tags_on_page_id"
    t.index ["tag_id"], name: "index_page_tags_on_tag_id"
  end

  create_table "pages", force: :cascade do |t|
    t.string "name"
    t.text "content"
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "folder_id"
    t.text "parameterized_name"
    t.integer "sort_order"
    t.text "short_key"
    t.index ["folder_id"], name: "index_pages_on_folder_id"
    t.index ["short_key"], name: "index_pages_on_short_key", unique: true
    t.index ["user_id"], name: "index_pages_on_user_id"
  end

  create_table "pghero_query_stats", force: :cascade do |t|
    t.text "database"
    t.text "user"
    t.text "query"
    t.bigint "query_hash"
    t.float "total_time"
    t.bigint "calls"
    t.datetime "captured_at", precision: nil
    t.index ["database", "captured_at"], name: "index_pghero_query_stats_on_database_and_captured_at"
  end

  create_table "production_scripts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "feature_build_id"
    t.string "title", null: false
    t.text "code", null: false
    t.string "commit_sha", null: false
    t.integer "status", default: 0, null: false
    t.string "edited_by", null: false
    t.datetime "approved_at"
    t.datetime "started_at"
    t.datetime "ran_at"
    t.integer "exit_status"
    t.text "output"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["feature_build_id"], name: "index_production_scripts_on_feature_build_id"
    t.index ["status"], name: "index_production_scripts_on_status"
    t.index ["user_id"], name: "index_production_scripts_on_user_id"
  end

  create_table "progress_bars", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "key", null: false
    t.text "title", null: false
    t.text "icon"
    t.text "color"
    t.datetime "starts_at"
    t.datetime "ends_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "key"], name: "index_progress_bars_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_progress_bars_on_user_id"
  end

  create_table "quest_boards", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.jsonb "data", default: {}, null: false
    t.integer "rev", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "name", null: false
    t.string "icon"
    t.string "icon_color"
    t.binary "icon_png"
    t.string "kind", default: "quests", null: false
    t.index ["user_id"], name: "index_quest_boards_on_user_id"
  end

  create_table "reading_keys", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "key", null: false
    t.integer "kind", null: false
    t.text "name"
    t.text "unit"
    t.bigint "open_reading_id"
    t.string "writer_type"
    t.bigint "writer_id"
    t.datetime "written_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "pending"
    t.index ["user_id", "key"], name: "index_reading_keys_on_user_id_and_key", unique: true
    t.index ["user_id", "key"], name: "index_reading_keys_on_user_id_and_key_prefix", opclass: { key: :text_pattern_ops }
  end

  create_table "reading_rules", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "pattern", null: false
    t.integer "mode", default: 0, null: false
    t.decimal "threshold"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "minimum"
    t.decimal "maximum"
    t.decimal "spike"
    t.index ["user_id", "pattern"], name: "index_reading_rules_on_user_id_and_pattern", unique: true
  end

  create_table "readings", force: :cascade do |t|
    t.bigint "reading_key_id", null: false
    t.decimal "number"
    t.text "text"
    t.decimal "lat"
    t.decimal "lng"
    t.datetime "recorded_at", null: false
    t.datetime "last_seen_at", null: false
    t.integer "count", default: 1, null: false
    t.datetime "created_at", null: false
    t.index ["reading_key_id", "recorded_at"], name: "index_readings_on_reading_key_id_and_recorded_at"
  end

  create_table "recipe_favorites", id: :serial, force: :cascade do |t|
    t.integer "recipe_id"
    t.integer "favorited_by_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["favorited_by_id"], name: "index_recipe_favorites_on_favorited_by_id"
  end

  create_table "recipe_shares", id: :serial, force: :cascade do |t|
    t.integer "recipe_id"
    t.integer "shared_to_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["shared_to_id"], name: "index_recipe_shares_on_shared_to_id"
  end

  create_table "recipes", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.string "title"
    t.string "kitchen_of"
    t.text "ingredients"
    t.text "instructions"
    t.boolean "public"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.text "description"
    t.string "friendly_url"
    t.string "servings"
    t.string "prep_time"
    t.string "cook_time"
    t.text "notes"
    t.text "timers"
    t.text "tags", default: [], null: false, array: true
    t.index ["user_id"], name: "index_recipes_on_user_id"
  end

  create_table "record_links", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "source_kind", null: false
    t.text "source_name", null: false
    t.text "source_scope"
    t.integer "source_name_match", default: 0, null: false
    t.integer "source_scope_match", default: 0, null: false
    t.integer "target_kind", null: false
    t.text "target_name", null: false
    t.text "target_scope"
    t.boolean "ask_who", default: false, null: false
    t.boolean "reverse", default: false, null: false
    t.boolean "enabled", default: true, null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "user_id, source_kind, lower(source_name), COALESCE(lower(source_scope), ''::text), target_kind, lower(target_name), COALESCE(lower(target_scope), ''::text)", name: "index_record_links_uniqueness", unique: true
    t.index ["user_id", "source_kind", "source_name"], name: "index_record_links_on_source"
    t.index ["user_id", "target_kind", "target_name"], name: "index_record_links_on_target"
  end

  create_table "recording_skips", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "key", null: false
    t.string "label"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "key"], name: "index_recording_skips_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_recording_skips_on_user_id"
  end

  create_table "recording_transcripts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "kind", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.integer "version", default: 1, null: false
    t.string "session"
    t.string "style"
    t.bigint "conversation_id"
    t.bigint "job_application_id"
    t.bigint "job_transcript_id"
    t.bigint "job_note_id"
    t.string "title"
    t.datetime "started_at"
    t.jsonb "result", default: {}, null: false
    t.string "error"
    t.datetime "relayed_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_recording_transcripts_on_conversation_id"
    t.index ["job_application_id"], name: "index_recording_transcripts_on_job_application_id"
    t.index ["job_note_id"], name: "index_recording_transcripts_on_job_note_id"
    t.index ["job_transcript_id"], name: "index_recording_transcripts_on_job_transcript_id"
    t.index ["status"], name: "index_recording_transcripts_on_status"
    t.index ["user_id", "session"], name: "index_recording_transcripts_on_user_id_and_session", unique: true, where: "(session IS NOT NULL)"
    t.index ["user_id"], name: "index_recording_transcripts_on_user_id"
  end

  create_table "rituals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "description"
    t.jsonb "steps", default: [], null: false
    t.boolean "enabled", default: true, null: false
    t.integer "run_count", default: 0, null: false
    t.datetime "last_run_at"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "position"
    t.text "tags", default: [], null: false, array: true
    t.index "user_id, lower((name)::text)", name: "index_rituals_on_user_and_name", unique: true
    t.index ["user_id", "position"], name: "index_rituals_pinned", where: "(\"position\" IS NOT NULL)"
    t.index ["user_id"], name: "index_rituals_on_user_id"
  end

  create_table "rlcraft_map_locations", id: :serial, force: :cascade do |t|
    t.integer "x_coord"
    t.integer "y_coord"
    t.string "title"
    t.string "location_type"
    t.string "description"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "sections", force: :cascade do |t|
    t.text "name", null: false
    t.text "color", null: false
    t.integer "sort_order", null: false
    t.bigint "list_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["list_id"], name: "index_sections_on_list_id"
  end

  create_table "shared_pages", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["page_id", "user_id"], name: "index_shared_pages_on_page_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_shared_pages_on_user_id"
  end

  create_table "shared_spells", force: :cascade do |t|
    t.bigint "spell_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["spell_id", "user_id"], name: "index_shared_spells_on_spell_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_shared_spells_on_user_id"
  end

  create_table "short_links", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "key", null: false
    t.text "url", null: false
    t.integer "visits", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_short_links_on_key", unique: true
    t.index ["user_id"], name: "index_short_links_on_user_id"
  end

  create_table "spell_drafts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "conversation_id"
    t.bigint "spell_id"
    t.integer "status", default: 0, null: false
    t.integer "action"
    t.text "request", null: false
    t.uuid "session_id", null: false
    t.jsonb "proposal", default: {}, null: false
    t.jsonb "before", default: {}, null: false
    t.text "summary"
    t.text "question"
    t.text "error"
    t.bigint "activity_id"
    t.datetime "proposed_at"
    t.datetime "decided_at"
    t.datetime "close_at"
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "branch_schema"
    t.index ["conversation_id"], name: "index_spell_drafts_on_conversation_id"
    t.index ["spell_id"], name: "index_spell_drafts_on_spell_id"
    t.index ["user_id", "status"], name: "index_spell_drafts_on_user_id_and_status"
    t.index ["user_id"], name: "index_spell_drafts_on_user_id"
  end

  create_table "spells", force: :cascade do |t|
    t.uuid "uuid", default: -> { "uuid_generate_v4()" }
    t.bigint "user_id"
    t.integer "sort_order"
    t.text "name"
    t.text "prophecy"
    t.text "attunement"
    t.text "code"
    t.boolean "enabled", default: true
    t.datetime "next_cast_at"
    t.datetime "last_cast_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "last_status"
    t.bigint "tome_id"
    t.integer "tree_order"
    t.datetime "archived_at"
    t.text "description"
    t.boolean "familiar_enabled", default: false, null: false
    t.text "short_key"
    t.text "cast_note"
    t.index ["familiar_enabled"], name: "index_spells_on_familiar_enabled", where: "familiar_enabled"
    t.index ["short_key"], name: "index_spells_on_short_key", unique: true
    t.index ["tome_id"], name: "index_spells_on_tome_id"
    t.index ["user_id"], name: "index_spells_on_user_id"
  end

  create_table "summonses", force: :cascade do |t|
    t.text "question"
    t.jsonb "params"
    t.jsonb "options"
    t.jsonb "response"
    t.integer "answer_type"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_summonses_on_user_id"
  end

  create_table "survey_question_answer_results", id: :serial, force: :cascade do |t|
    t.integer "survey_id"
    t.integer "survey_result_id"
    t.integer "survey_question_id"
    t.integer "survey_question_answer_id"
    t.integer "value"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_question_answer_id"], name: "index_answer_result_ids"
  end

  create_table "survey_question_answers", id: :serial, force: :cascade do |t|
    t.integer "survey_id"
    t.integer "survey_question_id"
    t.text "text"
    t.integer "position"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_question_id"], name: "index_survey_question_answers_on_survey_question_id"
  end

  create_table "survey_questions", id: :serial, force: :cascade do |t|
    t.integer "survey_id"
    t.text "text"
    t.integer "position"
    t.integer "format", default: 0
    t.integer "score_split_question"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_id"], name: "index_survey_questions_on_survey_id"
  end

  create_table "survey_result_details", id: :serial, force: :cascade do |t|
    t.integer "survey_id"
    t.integer "survey_result_id"
    t.text "description"
    t.integer "value"
    t.integer "conditional"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_id"], name: "index_survey_result_details_on_survey_id"
    t.index ["survey_result_id"], name: "index_survey_result_details_on_survey_result_id"
  end

  create_table "survey_results", id: :serial, force: :cascade do |t|
    t.integer "survey_id"
    t.text "name"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_id"], name: "index_survey_results_on_survey_id"
  end

  create_table "surveys", id: :serial, force: :cascade do |t|
    t.text "name"
    t.text "slug"
    t.text "description"
    t.boolean "randomize_answers", default: true
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "score_type", default: 0
  end

  create_table "tags", force: :cascade do |t|
    t.text "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "timer_page_buttons", force: :cascade do |t|
    t.bigint "timer_page_id", null: false
    t.text "label", default: "", null: false
    t.text "color"
    t.text "target_url", null: false
    t.integer "sort_order", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["timer_page_id", "sort_order"], name: "index_timer_page_buttons_on_timer_page_id_and_sort_order"
    t.index ["timer_page_id"], name: "index_timer_page_buttons_on_timer_page_id"
  end

  create_table "timer_pages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "name", default: "", null: false
    t.text "slug", null: false
    t.integer "sort_order", default: 0, null: false
    t.integer "layout_mode", default: 0, null: false
    t.jsonb "sections", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "meta", default: {}, null: false
    t.string "icon"
    t.string "icon_color"
    t.binary "icon_png"
    t.index ["user_id", "slug"], name: "index_timer_pages_on_user_id_and_slug", unique: true
    t.index ["user_id"], name: "index_timer_pages_on_user_id"
  end

  create_table "timer_quick_buttons", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "label"
    t.integer "duration_seconds"
    t.integer "sort_order", default: 0, null: false
    t.text "color"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "template", default: {}, null: false
    t.boolean "pinned", default: true, null: false
    t.bigint "timer_page_id"
    t.index ["timer_page_id"], name: "index_timer_quick_buttons_on_timer_page_id"
    t.index ["user_id", "pinned", "sort_order"], name: "index_timer_quick_buttons_on_user_id_and_pinned_and_sort_order"
    t.index ["user_id", "sort_order"], name: "index_timer_quick_buttons_on_user_id_and_sort_order"
    t.index ["user_id"], name: "index_timer_quick_buttons_on_user_id"
  end

  create_table "timer_share_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "timer_id"
    t.bigint "timer_page_id"
    t.string "token", null: false
    t.integer "access_mode", default: 0, null: false
    t.datetime "revoked_at"
    t.datetime "expires_at"
    t.integer "hit_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["timer_id"], name: "index_timer_share_tokens_on_timer_id"
    t.index ["timer_page_id"], name: "index_timer_share_tokens_on_timer_page_id"
    t.index ["token"], name: "index_timer_share_tokens_on_token", unique: true
    t.index ["user_id"], name: "index_timer_share_tokens_on_user_id"
    t.check_constraint "((timer_id IS NOT NULL)::integer + (timer_page_id IS NOT NULL)::integer) = 1", name: "timer_share_tokens_target_xor"
  end

  create_table "timers", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "timer_page_id"
    t.text "name", default: "", null: false
    t.integer "kind", default: 0, null: false
    t.text "color"
    t.integer "section_id"
    t.integer "pos_x", default: 0, null: false
    t.integer "pos_y", default: 0, null: false
    t.integer "width", default: 0, null: false
    t.integer "height", default: 0, null: false
    t.bigint "duration_ms"
    t.datetime "started_at"
    t.datetime "paused_at"
    t.bigint "paused_remaining_ms"
    t.datetime "end_at"
    t.boolean "repeat", default: false, null: false
    t.integer "repeat_count", default: 0, null: false
    t.boolean "require_confirm_tap", default: false, null: false
    t.integer "value", default: 0, null: false
    t.integer "step", default: 1, null: false
    t.integer "min_value"
    t.integer "max_value"
    t.integer "reset_value", default: 0, null: false
    t.jsonb "dial_config", default: {}, null: false
    t.integer "dial_step_index", default: 0, null: false
    t.jsonb "callbacks", default: [], null: false
    t.string "fire_jid"
    t.datetime "fire_scheduled_for"
    t.datetime "fired_at"
    t.datetime "confirmed_at"
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "disabled", default: false, null: false
    t.jsonb "metadata", default: {}, null: false
    t.index ["end_at"], name: "index_timers_pending_fire", where: "((end_at IS NOT NULL) AND (fired_at IS NULL))"
    t.index ["fire_jid"], name: "index_timers_on_fire_jid", unique: true, where: "(fire_jid IS NOT NULL)"
    t.index ["timer_page_id"], name: "index_timers_on_timer_page_id"
    t.index ["user_id", "kind", "archived_at"], name: "index_timers_on_user_id_and_kind_and_archived_at"
    t.index ["user_id"], name: "index_timers_on_user_id"
  end

  create_table "tomes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "parent_id"
    t.text "name", null: false
    t.integer "sort_order"
    t.boolean "collapsed", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["parent_id"], name: "index_tomes_on_parent_id"
    t.index ["user_id"], name: "index_tomes_on_user_id"
  end

  create_table "user_dashboards", force: :cascade do |t|
    t.bigint "user_id"
    t.jsonb "blocks"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_user_dashboards_on_user_id"
  end

  create_table "user_feature_roles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "feature_role_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["feature_role_id"], name: "index_user_feature_roles_on_feature_role_id"
    t.index ["user_id", "feature_role_id"], name: "index_user_feature_roles_on_user_id_and_feature_role_id", unique: true
  end

  create_table "user_lists", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.integer "list_id"
    t.boolean "is_owner"
    t.integer "sort_order"
    t.boolean "default", default: false
    t.integer "menu_position"
    t.index ["list_id"], name: "index_user_lists_on_list_id"
    t.index ["user_id"], name: "index_user_lists_on_user_id"
  end

  create_table "user_push_subscriptions", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.string "sub_auth"
    t.string "endpoint"
    t.string "p256dh"
    t.string "auth"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "registered_at", precision: nil
    t.string "channel", default: "speak", null: false
    t.string "device_id"
    t.integer "endpoint_changes", default: 0, null: false
    t.datetime "retired_at"
    t.index ["user_id", "channel", "device_id"], name: "idx_on_user_id_channel_device_id_73f8745e23"
    t.index ["user_id", "channel"], name: "index_user_push_subscriptions_on_user_id_and_channel"
  end

  create_table "user_survey_responses", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.integer "survey_id"
    t.integer "user_survey_id"
    t.integer "survey_question_id"
    t.integer "survey_question_answer_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_question_answer_id"], name: "index_user_survey_responses_on_survey_question_answer_id"
    t.index ["user_id"], name: "index_user_survey_responses_on_user_id"
    t.index ["user_survey_id"], name: "index_user_survey_responses_on_user_survey_id"
  end

  create_table "user_surveys", id: :serial, force: :cascade do |t|
    t.integer "user_id"
    t.integer "survey_id"
    t.text "token"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["survey_id"], name: "index_user_surveys_on_survey_id"
    t.index ["user_id"], name: "index_user_surveys_on_user_id"
  end

  create_table "users", id: :serial, force: :cascade do |t|
    t.string "username"
    t.string "password_digest"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "phone"
    t.string "invitation_token"
    t.integer "role", default: 0
    t.boolean "dark_mode"
    t.string "email"
    t.bigint "chore_household_id"
    t.jsonb "chore_notify_prefs", default: {}, null: false
    t.jsonb "familiar_features", default: [], null: false
    t.jsonb "familiar_prefs", default: {}, null: false
    t.jsonb "hot_links", default: [], null: false
    t.jsonb "hot_link_places", default: {}, null: false
    t.jsonb "hot_link_pages", default: [], null: false
    t.jsonb "app_installs", default: [], null: false
    t.jsonb "feature_flags", default: [], null: false
    t.integer "household_box_access", default: 2, null: false
    t.string "timezone"
    t.string "nickname"
    t.index ["chore_household_id"], name: "index_users_on_chore_household_id"
  end

  create_table "voice_note_audios", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "session", null: false
    t.string "piece", null: false
    t.datetime "started_at", null: false
    t.float "duration", default: 0.0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "style"
    t.bigint "conversation_id"
    t.string "side"
    t.index ["conversation_id"], name: "index_voice_note_audios_on_conversation_id"
    t.index ["session", "piece"], name: "index_voice_note_audios_on_session_and_piece", unique: true
    t.index ["session", "started_at"], name: "index_voice_note_audios_on_session_and_started_at"
    t.index ["user_id"], name: "index_voice_note_audios_on_user_id"
  end

  create_table "vows", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "invoke", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "execute_at", null: false
    t.text "jid"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "name"
    t.datetime "started_at"
    t.datetime "completed_at"
    t.integer "auth_type"
    t.integer "auth_type_id"
    t.bigint "source_item_id"
    t.integer "offset_seconds"
    t.jsonb "condition"
    t.bigint "anchor_occurrence_id"
    t.integer "source_edge", default: 0, null: false
    t.bigint "interaction_id"
    t.index ["anchor_occurrence_id"], name: "index_vows_on_anchor_occurrence_id"
    t.index ["execute_at"], name: "index_vows_on_pending_execute_at", where: "(jid IS NULL)"
    t.index ["interaction_id"], name: "index_vows_on_interaction_id"
    t.index ["source_item_id"], name: "index_vows_on_source_item_id"
    t.index ["user_id", "invoke"], name: "index_vows_on_not_started", where: "(started_at IS NULL)"
    t.index ["user_id"], name: "index_vows_on_user_id"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "agenda_guests", "agenda_items", on_delete: :cascade
  add_foreign_key "agenda_guests", "contacts", on_delete: :cascade
  add_foreign_key "agenda_invitations", "agenda_items", on_delete: :cascade
  add_foreign_key "agenda_invitations", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "agenda_invitations", "users", on_delete: :cascade
  add_foreign_key "agenda_items", "agenda_schedules"
  add_foreign_key "agenda_items", "agendas"
  add_foreign_key "agenda_items", "chores", on_delete: :cascade
  add_foreign_key "agenda_notification_settings", "agendas"
  add_foreign_key "agenda_notification_settings", "users"
  add_foreign_key "agenda_preferences", "agendas", column: "default_agenda_id", on_delete: :nullify
  add_foreign_key "agenda_preferences", "users"
  add_foreign_key "agenda_reminder_deliveries", "users"
  add_foreign_key "agenda_reminders", "agenda_items", on_delete: :cascade
  add_foreign_key "agenda_reminders", "agenda_schedules", on_delete: :cascade
  add_foreign_key "agenda_reminders", "users"
  add_foreign_key "agenda_schedules", "agendas"
  add_foreign_key "agenda_share_invites", "agendas", on_delete: :cascade
  add_foreign_key "agenda_share_invites", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "agenda_share_invites", "users", on_delete: :cascade
  add_foreign_key "agenda_shares", "agendas"
  add_foreign_key "agenda_shares", "users"
  add_foreign_key "agendas", "google_accounts"
  add_foreign_key "agendas", "users"
  add_foreign_key "anchor_occurrences", "anchors"
  add_foreign_key "anchors", "users"
  add_foreign_key "app_device_submissions", "app_devices"
  add_foreign_key "app_device_submissions", "users"
  add_foreign_key "app_devices", "users"
  add_foreign_key "app_live_activities", "app_devices"
  add_foreign_key "app_panels", "users"
  add_foreign_key "archetypes", "users"
  add_foreign_key "background_processes", "users"
  add_foreign_key "bank_transactions", "action_events", on_delete: :nullify
  add_foreign_key "bank_transactions", "bank_accounts"
  add_foreign_key "bank_transactions", "bank_transactions", column: "transfer_counterpart_id", on_delete: :nullify
  add_foreign_key "box_shares", "chore_households", on_delete: :cascade
  add_foreign_key "box_shares", "users", on_delete: :cascade
  add_foreign_key "boxes", "users"
  add_foreign_key "cast_logs", "interactions", on_delete: :nullify, validate: false
  add_foreign_key "chore_completions", "chores"
  add_foreign_key "chore_completions", "chores", column: "parent_chore_id"
  add_foreign_key "chore_completions", "users"
  add_foreign_key "chore_completions", "users", column: "recorded_by_user_id"
  add_foreign_key "chore_credit_buttons", "chore_households"
  add_foreign_key "chore_credit_buttons", "chores"
  add_foreign_key "chore_credit_buttons", "users", column: "created_by_user_id"
  add_foreign_key "chore_credit_buttons", "users", column: "credit_user_id"
  add_foreign_key "chore_dailies", "chores", on_delete: :cascade
  add_foreign_key "chore_dailies", "users", on_delete: :cascade
  add_foreign_key "chore_goals", "chores"
  add_foreign_key "chore_goals", "users"
  add_foreign_key "chore_hot_picks", "chores"
  add_foreign_key "chore_household_memberships", "chore_households", on_delete: :cascade
  add_foreign_key "chore_household_memberships", "users"
  add_foreign_key "chore_households", "agendas", on_delete: :nullify
  add_foreign_key "chore_households", "users", column: "owner_user_id"
  add_foreign_key "chore_streak_bonuses", "chore_households"
  add_foreign_key "chore_streak_bonuses", "chores"
  add_foreign_key "chore_streaks", "chores"
  add_foreign_key "chore_streaks", "users"
  add_foreign_key "chore_transfers", "users", column: "from_user_id"
  add_foreign_key "chore_transfers", "users", column: "to_user_id"
  add_foreign_key "chore_withdrawals", "users"
  add_foreign_key "chores", "chore_households"
  add_foreign_key "chores", "chores", column: "parent_chore_id"
  add_foreign_key "chores", "users", column: "assigned_to_user_id"
  add_foreign_key "chores", "users", column: "created_by_user_id"
  add_foreign_key "ciphers", "users"
  add_foreign_key "companies", "users"
  add_foreign_key "contact_tags", "contacts"
  add_foreign_key "contact_tags", "tags"
  add_foreign_key "conversation_actions", "conversations"
  add_foreign_key "conversation_actions", "messages"
  add_foreign_key "conversation_actions", "users"
  add_foreign_key "conversations", "users"
  add_foreign_key "device_login_tokens", "users"
  add_foreign_key "emails", "users"
  add_foreign_key "familiar_activities", "conversations", on_delete: :nullify
  add_foreign_key "familiar_activities", "interactions", on_delete: :nullify
  add_foreign_key "familiar_activities", "users"
  add_foreign_key "familiar_ideas", "users"
  add_foreign_key "familiar_relays", "conversation_actions", column: "to_conversation_action_id"
  add_foreign_key "familiar_relays", "conversations", column: "from_conversation_id"
  add_foreign_key "familiar_relays", "conversations", column: "to_conversation_id"
  add_foreign_key "familiar_relays", "users", column: "from_user_id"
  add_foreign_key "familiar_relays", "users", column: "to_user_id"
  add_foreign_key "familiar_reminders", "conversations"
  add_foreign_key "familiar_reminders", "users"
  add_foreign_key "familiar_reminders", "users", column: "notify_user_id"
  add_foreign_key "familiar_usages", "conversations"
  add_foreign_key "familiar_usages", "messages"
  add_foreign_key "familiar_usages", "users"
  add_foreign_key "feature_builds", "conversations", on_delete: :nullify
  add_foreign_key "feature_builds", "feature_builds", column: "parent_id", on_delete: :nullify
  add_foreign_key "feature_builds", "feature_requests", on_delete: :nullify
  add_foreign_key "feature_builds", "messages", on_delete: :nullify
  add_foreign_key "feature_builds", "users"
  add_foreign_key "feature_requests", "conversations"
  add_foreign_key "feature_requests", "messages"
  add_foreign_key "feature_requests", "users"
  add_foreign_key "game_plays", "action_events"
  add_foreign_key "game_plays", "game_templates"
  add_foreign_key "game_plays", "users"
  add_foreign_key "game_rolls", "game_plays"
  add_foreign_key "game_score_entries", "game_plays"
  add_foreign_key "game_templates", "users"
  add_foreign_key "google_accounts", "users"
  add_foreign_key "handoffs", "feature_builds"
  add_foreign_key "handoffs", "users"
  add_foreign_key "hearth_spell_buttons", "spells"
  add_foreign_key "hearth_spell_buttons", "users"
  add_foreign_key "household_icons", "chore_households", on_delete: :cascade
  add_foreign_key "household_icons", "users", column: "uploaded_by_user_id"
  add_foreign_key "image_descriptions", "active_storage_blobs", column: "blob_id"
  add_foreign_key "image_descriptions", "users"
  add_foreign_key "instances", "archetypes", on_delete: :cascade
  add_foreign_key "instances", "users"
  add_foreign_key "interaction_effects", "interactions", on_delete: :cascade
  add_foreign_key "interactions", "interactions", column: "dispel_id", on_delete: :nullify
  add_foreign_key "interactions", "interactions", column: "parent_id", on_delete: :nullify
  add_foreign_key "interactions", "interactions", column: "reverts_id", on_delete: :nullify
  add_foreign_key "interactions", "users", on_delete: :cascade
  add_foreign_key "interview_preps", "agenda_items"
  add_foreign_key "interview_preps", "job_applications"
  add_foreign_key "interview_preps", "messages", on_delete: :nullify
  add_foreign_key "invoices", "companies"
  add_foreign_key "invoices", "users"
  add_foreign_key "job_applications", "users"
  add_foreign_key "job_notes", "job_applications"
  add_foreign_key "job_transcripts", "job_applications"
  add_foreign_key "job_transcripts", "job_notes"
  add_foreign_key "job_transcripts", "users"
  add_foreign_key "list_builders", "lists"
  add_foreign_key "list_builders", "users"
  add_foreign_key "list_changes", "list_items"
  add_foreign_key "list_changes", "lists"
  add_foreign_key "list_changes", "users"
  add_foreign_key "list_items", "sections"
  add_foreign_key "lookouts", "conversations"
  add_foreign_key "lookouts", "users"
  add_foreign_key "lookouts", "users", column: "notify_user_id"
  add_foreign_key "lore", "messages", column: "source_message_id"
  add_foreign_key "lore", "users"
  add_foreign_key "lore_notes", "lore"
  add_foreign_key "mail_deliveries", "users"
  add_foreign_key "meal_builders", "users"
  add_foreign_key "menu_dishes", "meal_builders", on_delete: :nullify
  add_foreign_key "menu_dishes", "recipes", on_delete: :nullify
  add_foreign_key "menu_dishes", "users", on_delete: :cascade
  add_foreign_key "menu_ingredients", "users", on_delete: :cascade
  add_foreign_key "menu_meals", "menu_dishes", column: "dish_id", on_delete: :cascade
  add_foreign_key "menu_meals", "users", on_delete: :cascade
  add_foreign_key "message_shares", "conversations"
  add_foreign_key "message_shares", "messages"
  add_foreign_key "message_shares", "users"
  add_foreign_key "messages", "conversations"
  add_foreign_key "messages", "users"
  add_foreign_key "model_prints", "conversations", on_delete: :nullify
  add_foreign_key "model_prints", "users"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_grants", "users", column: "resource_owner_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "users", column: "resource_owner_id"
  add_foreign_key "omens", "conversations"
  add_foreign_key "omens", "messages"
  add_foreign_key "omens", "users"
  add_foreign_key "oracles", "users"
  add_foreign_key "page_tags", "pages"
  add_foreign_key "page_tags", "tags"
  add_foreign_key "pages", "users"
  add_foreign_key "production_scripts", "feature_builds"
  add_foreign_key "production_scripts", "users"
  add_foreign_key "progress_bars", "users"
  add_foreign_key "quest_boards", "users"
  add_foreign_key "reading_keys", "users"
  add_foreign_key "reading_rules", "users"
  add_foreign_key "readings", "reading_keys"
  add_foreign_key "recording_skips", "users"
  add_foreign_key "recording_transcripts", "conversations", on_delete: :nullify
  add_foreign_key "recording_transcripts", "job_applications", on_delete: :cascade
  add_foreign_key "recording_transcripts", "job_notes", on_delete: :nullify
  add_foreign_key "recording_transcripts", "job_transcripts", on_delete: :nullify
  add_foreign_key "recording_transcripts", "users"
  add_foreign_key "rituals", "users"
  add_foreign_key "sections", "lists"
  add_foreign_key "shared_pages", "pages"
  add_foreign_key "shared_pages", "users"
  add_foreign_key "shared_spells", "spells"
  add_foreign_key "shared_spells", "users"
  add_foreign_key "short_links", "users"
  add_foreign_key "spell_drafts", "conversations"
  add_foreign_key "spell_drafts", "spells"
  add_foreign_key "spell_drafts", "users"
  add_foreign_key "spells", "tomes"
  add_foreign_key "timer_page_buttons", "timer_pages", on_delete: :cascade
  add_foreign_key "timer_pages", "users"
  add_foreign_key "timer_quick_buttons", "timer_pages"
  add_foreign_key "timer_quick_buttons", "users"
  add_foreign_key "timer_share_tokens", "timer_pages"
  add_foreign_key "timer_share_tokens", "timers"
  add_foreign_key "timer_share_tokens", "users"
  add_foreign_key "timers", "timer_pages"
  add_foreign_key "timers", "users"
  add_foreign_key "tomes", "tomes", column: "parent_id"
  add_foreign_key "tomes", "users"
  add_foreign_key "user_feature_roles", "feature_roles", on_delete: :cascade
  add_foreign_key "user_feature_roles", "users", on_delete: :cascade
  add_foreign_key "users", "chore_households"
  add_foreign_key "voice_note_audios", "conversations", on_delete: :nullify
  add_foreign_key "voice_note_audios", "users"
  add_foreign_key "vows", "agenda_items", column: "source_item_id", on_delete: :cascade
  add_foreign_key "vows", "anchor_occurrences", on_delete: :cascade
  add_foreign_key "vows", "interactions", on_delete: :nullify
end
