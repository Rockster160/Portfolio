module AgendaTravelChain
  # Recomputes the per-day travel chain for one user. Idempotent and
  # short-circuiting: if no candidate event's chain-input has changed since
  # the last sync, no AddressBook calls, no DB writes.
  #
  # Persistence model — all under `metadata["travel"]`, keyed by event:
  #   location_address       (string)  — resolved street address from the
  #                                       Resolver (Places-API formatted for
  #                                       casual names like "Costco", raw
  #                                       text for full addresses). The
  #                                       Distance Matrix call uses this so
  #                                       Google can disambiguate; the user's
  #                                       typed `event.location` stays as-is
  #                                       for display.
  #   location_lat / _lng    (float)   — geocoded coords (sticky until address text changes)
  #   location_fingerprint   (sha)     — invalidates lat/lng resolution
  #   travel_from            (string)  — "Home", a previous event's location,
  #                                       or the event's `from:` override
  #   travel_from_kind       (string)  — "home" | "event" | "override"
  #   travel_seconds         (int)     — drive seconds for the incoming leg
  #   travel_minutes         (int)     — ceil-rounded minutes
  #   chain_predecessor_id   (int|nil)
  #   chain_successor_id     (int|nil)
  #   chain_head_id          (int)     — self if solo head
  #   leave_at               (int)     — epoch: when the user should start driving for this leg
  #   post_travel_to         (string)  — where the user is headed AFTER the
  #                                       event: the `to:` override text, or
  #                                       Home for the default return trip
  #   post_travel_to_kind    (string)  — "override" (explicit `to:`) | "home"
  #                                       (default return trip) | nil (chained
  #                                       onward, or Home unknown)
  #   post_travel_seconds    (int)     — drive seconds for the outgoing leg
  #                                       (event.location → post_travel_to)
  #   post_travel_minutes    (int)     — ceil-rounded minutes for the outgoing leg
  #   post_arrive_at         (int)     — epoch: end_at + post_travel_seconds
  #                                       (when the user arrives at post_travel_to)
  #   overrides              (hash)    — { nonav, notme, bike, before, after, from, to }
  #                                       Echoed verbatim so the travel spells
  #                                       read the SAME parse the chain used.
  #   travel_by              (string)  — "car" | "bike" | "walk": how this leg
  #                                       is travelled, the event's choice with
  #                                       the `bike` note line folded in. Only a
  #                                       car leg chains, and a walk is measured
  #                                       on foot.
  #   input_fingerprint      (sha)     — full chain-input hash; skip recompute when matched
  class Service
    FROM_KIND_HOME = "home".freeze
    FROM_KIND_EVENT = "event".freeze
    FROM_KIND_OVERRIDE = "override".freeze

    # Agenda-name fragments (case-insensitive) for calendars the user has
    # explicitly opted OUT of travel calculations. Mirrors the original
    # spell 388 check (`agendaName.contains?("oneclaimsolution")`). Add
    # entries here as the user opts more calendars out — or migrate to a
    # per-agenda flag later if the list grows.
    EXCLUDED_AGENDA_FRAGMENTS = %w[oneclaimsolution].freeze

    def initialize(user, date, mode: :normal)
      @user = user
      @date = date
      @mode = mode
      @resolver = Resolver.new(user)
      @overrides_cache = {}
      # Agendas whose items had a metadata write this run. Collected so
      # we can broadcast a single fan-out at the end — `update_columns`
      # in `apply_metadata!` bypasses after_commit, which means clients
      # never see chain recomputes live (they only catch up on a hard
      # reload or focus refresh) unless we explicitly notify here. This
      # is what caused a cross-day move to leave a stale `chain_prev_end_at`
      # visible on screen until the user manually reloaded.
      @touched_agendas = {}
    end

    def run
      candidates = collect_candidates
      clear_dropouts(candidates)

      if candidates.any?
        # Backfill skips per-event geocoding — those events were created
        # before phase 1 and don't have lat/lng cached, and per-event nav
        # uses the raw event.location string anyway. Saves a Google
        # round-trip per event during the migration sweep.
        ensure_resolved_all(candidates) unless backfill?
        links = link_pairs(candidates)
        head_for = compute_head_map(candidates, links)

        # Now write metadata. The fingerprint short-circuit is evaluated PER
        # event during write — events whose effective inputs match their stored
        # fingerprint just skip the write entirely.
        candidates.each do |evt|
          persist_event(evt, links, head_for, candidates)
        end
      end

      broadcast_touched_agendas!
    end

    private

    # ----- candidate selection -------------------------------------------------

    def collect_candidates
      scope = @user.calendar_agenda_items
        .not_cancelled
        .where(kind: ::AgendaItem.kinds[:event])
        .where(all_day: false)
        .where(start_at: day_range)
        .where.not(location: [nil, ""])
        .includes(:agenda)
        .order(:start_at, :id)
      scope.to_a.reject { |evt|
        ::TravelBy::NO_TRIP.include?(travel_mode_for(evt)) ||
          excluded_agenda?(evt) ||
          ::AddressBook.non_travelable?(evt.location)
      }
    end

    # An event whose host agenda is on the user's opt-out list — e.g.
    # the OCS work calendar where events are virtual / on-site by default
    # and travel invocations would be noise.
    def excluded_agenda?(evt)
      name = evt.agenda&.name.to_s.downcase
      EXCLUDED_AGENDA_FRAGMENTS.any? { |frag| name.include?(frag) }
    end

    def day_range
      @user.timezone {
        zone = Time.zone
        start = zone.local(@date.year, @date.month, @date.day)
        start..(start + 1.day)
      }
    end

    def overrides_for(evt)
      @overrides_cache[evt.id] ||= OverrideParser.parse(evt.notes)
    end

    def travel_mode_for(evt)
      @travel_modes ||= {}
      @travel_modes[evt.id] ||= evt.travel_mode
    end

    # How a leg to or from this event is measured: on foot for a walk, on the
    # road for everything else.
    def distance_mode_for(evt)
      ::TravelBy::DISTANCE_MODES.fetch(travel_mode_for(evt), :driving)
    end

    # Events whose previous run wrote `metadata["travel"]` but which no longer
    # qualify (location cleared, nonav added, all_day toggled, destroyed)
    # need their stored chain pointers cleared so the calendar/invocations stop
    # treating them as chain participants.
    #
    # Scoped to the candidate base (kind=event, all_day=false, has location)
    # — non-event items (tasks, invocations) can legitimately carry travel
    # metadata from spell 388 and must not be stripped here.
    def clear_dropouts(current)
      current_ids = current.map(&:id).to_set
      @user.calendar_agenda_items
        .where(kind: ::AgendaItem.kinds[:event])
        .where(all_day: false)
        .where(start_at: day_range)
        .where("metadata ? 'travel'")
        .find_each do |evt|
          next if current_ids.include?(evt.id)
          next if evt.metadata["travel"].blank?

          write_metadata(evt, nil)
        end
    end

    # ----- geocode resolution (sticky) ----------------------------------------

    # Everything `ensure_resolved` owns, which is everything a failed resolve
    # has to clear.
    RESOLVED_KEYS = %w[
      location_address
      location_lat
      location_lng
      location_fingerprint
    ].freeze
    private_constant :RESOLVED_KEYS

    def ensure_resolved_all(candidates)
      candidates.each { |evt| ensure_resolved(evt) }
    end

    def ensure_resolved(evt)
      fp = location_fingerprint(evt)
      return if evt.metadata.dig("travel", "location_fingerprint") == fp

      res = @resolver.resolve_location(nav_target(evt))
      return forget_resolution(evt) if res.nil?

      merge_travel_metadata(evt,
        "location_address"     => res[:address],
        "location_lat"         => res[:lat],
        "location_lng"         => res[:lng],
        "location_fingerprint" => fp,
      )
    end

    # A resolve that failed has to take the OLD answer with it. The fingerprint
    # not matching means the location TEXT changed, so the address sitting here
    # was resolved from somewhere this event no longer is - and `resolved_location`
    # prefers it over the typed location for the Distance Matrix call, so leaving
    # it reports a confident drive to the wrong place rather than no drive at
    # all. With it gone the leg is measured against the location as typed, which
    # Distance Matrix often places even where the geocoder wouldn't.
    #
    # The fingerprint goes too, so the next run tries the resolve again instead
    # of treating the gap as settled.
    def forget_resolution(evt)
      travel = evt.metadata["travel"] || {}
      return if RESOLVED_KEYS.none? { |key| travel[key].present? }

      merge_travel_metadata(
        evt,
        location_address:     nil,
        location_lat:         nil,
        location_lng:         nil,
        location_fingerprint: nil,
      )
    end

    # The navigation target the geocoder/Distance Matrix actually resolves.
    # `travel_nav_address` lets the user keep `location` as a display-only
    # name ("Eyebrow appointment") while pointing the car and drive-time
    # math at a real address. Blank falls back to the location text.
    def nav_target(evt)
      evt.travel_nav_address.presence || evt.location
    end

    def location_fingerprint(evt)
      ::Digest::SHA256.hexdigest([evt.location, evt.travel_nav_address].map(&:to_s).join("\x1f"))
    end

    # ----- chain linking ------------------------------------------------------

    # Each event rolls forward from the nearest earlier event on the same
    # person's day, skipping anyone else's in between. A partner's own
    # calendar is visible here but isn't a trip this person takes, so it
    # neither starts nor interrupts their chain; a joint calendar belongs to
    # both and links either way. A predecessor already handed to an earlier
    # successor stays with it, since an event can only roll into one trip. An
    # event still going on when B starts isn't where they're coming from: on a
    # joint calendar that's the other person's outing, so B looks further back.
    def link_pairs(events)
      events.each_with_index.with_object({}) { |(b, idx), links|
        a = events.first(idx).reverse.find { |earlier|
          earlier.end_at <= b.start_at && shares_person?(earlier, b)
        }
        next if a.nil? || links.dig(a.id, :successor_id)
        next unless chain?(a, b)

        (links[a.id] ||= {})[:successor_id] = b.id
        (links[b.id] ||= {})[:predecessor_id] = a.id
      }
    end

    def shares_person?(a, b)
      subject_ids_for(a).intersect?(subject_ids_for(b))
    end

    def subject_ids_for(evt)
      @subject_ids ||= {}
      @subject_ids[evt.agenda_id] ||= evt.agenda.subject_users.pluck(:id).to_set
    end

    # Overlap rule: A chains to B when "go home, then leave for B from home"
    # wouldn't actually have time to happen. before/after overrides shift
    # the endpoints we compute against.
    #
    # In `backfill` mode the home-leg seconds come straight from each
    # event's cached `travel_minutes` (the OLD spell 388 wrote it as a
    # Home→event distance, and we assume travel is symmetric — burning a
    # fresh Google query just to confirm that on every event would torch
    # the Distance Matrix budget for no real gain). The fresh A→B drive
    # only fires AFTER chain is confirmed, inside persist_event.
    def chain?(a, b)
      # `from:` on B asserts an explicit start that isn't A's location — chain
      # detection no longer applies because B isn't rolling forward from A.
      return false if overrides_for(b)[:from].present?
      # Anything but the car on either side breaks the link in both directions.
      # The car never goes to a ride or a walk, so B can't roll forward from A's
      # location (the car is still at Home), and A can't hand off to a trip it
      # isn't part of. Each side falls back to the Home default: A gets its
      # return-home leg, B leaves from Home.
      return false unless travel_mode_for(a) == :car && travel_mode_for(b) == :car

      a_out = outgoing_last_location(a)
      b_in  = incoming_first_location(b)
      return false if a_out.blank? || b_in.blank?

      a_to = overrides_for(a)[:to].presence
      if a_to
        # A is committed to `to:` after the event. The via-point is the
        # `to:` location instead of home — chain when B's required leave
        # time wouldn't accommodate the user arriving at to: and driving
        # onward to B.
        a_via = @resolver.travel_seconds(a_out, a_to, at: a.end_at)
        via_b = @resolver.travel_seconds(a_to, b_in, at: b.start_at)
        return false if a_via.nil? || via_b.nil?

        leave_for_b_via = b.start_at.to_i - (b.arrive_early_minutes.to_i * 60) - via_b
        a.end_at.to_i + a_via > leave_for_b_via
      else
        return false if home_text.blank?

        a_home = chain_home_seconds(a, a_out, a.end_at)
        home_b = chain_home_seconds(b, b_in,  b.start_at)
        return false if a_home.nil? || home_b.nil?

        leave_for_b_from_home = b.start_at.to_i - (b.arrive_early_minutes.to_i * 60) - home_b
        a.end_at.to_i + a_home > leave_for_b_from_home
      end
    end

    def chain_home_seconds(evt, other_loc, at)
      if backfill?
        cached = cached_travel_seconds(evt)
        return cached if cached&.positive?
      end
      @resolver.travel_seconds(other_loc, home_text, at: at)
    end

    def cached_travel_seconds(evt)
      nested = evt.metadata.dig("travel", "travel_seconds")
      nested.to_i.positive? ? nested.to_i : nil
    end

    def backfill?
      @mode == :backfill
    end

    # `to:` declares an explicit POST-event destination; treat it as the
    # final outgoing endpoint when present, otherwise fall back to the last
    # `after:` waypoint (legacy behavior) and finally the event's location.
    def outgoing_last_location(evt)
      overrides = overrides_for(evt)
      overrides[:to].presence ||
        overrides[:after].last&.dig(:location).presence ||
        resolved_location(evt) ||
        evt.location.to_s
    end

    def incoming_first_location(evt)
      overrides = overrides_for(evt)
      overrides[:before].first&.dig(:location).presence ||
        resolved_location(evt) ||
        evt.location.to_s
    end

    # Loose equality for two location strings — strip + downcase. Lets a
    # `from:Greens Lake Campground` on an event ALREADY at "Greens Lake
    # Campground" short-circuit the drive to 0 without a Google round-trip
    # (and without depending on Distance Matrix's behavior for same-point
    # queries, which can return small non-zero distances).
    def same_place?(a, b)
      return false if a.blank? || b.blank?

      a.to_s.strip.casecmp(b.to_s.strip).zero?
    end

    # Resolved street address stashed by `ensure_resolved` — prefer it over
    # the raw location text when feeding the Distance Matrix call, since
    # Google can't disambiguate casual names ("Texas Roadhouse" → which
    # branch?). Stays as the user-typed value for display (`travel_from`,
    # FE labels) — only the API-bound path uses the resolved version.
    def resolved_location(evt)
      evt.metadata.dig("travel", "location_address").presence
    end

    def home_text
      return @home_text if defined?(@home_text)

      @home_text = @resolver.home&.street.to_s
    end

    def compute_head_map(events, links)
      head = {}
      events.each do |evt|
        prev_id = links.dig(evt.id, :predecessor_id)
        head[evt.id] = prev_id ? head[prev_id] : evt.id
      end
      head
    end

    # ----- persistence --------------------------------------------------------

    def persist_event(evt, links, head_for, all_events)
      pred_id = links.dig(evt.id, :predecessor_id)
      succ_id = links.dig(evt.id, :successor_id)
      prev_pred_id = evt.metadata.dig("travel", "chain_predecessor_id")
      prev_succ_id = evt.metadata.dig("travel", "chain_successor_id")

      pred = pred_id && all_events.find { |candidate| candidate.id == pred_id }
      override_from = overrides_for(evt)[:from].presence
      from_text, from_kind = (
        if override_from
          [override_from, FROM_KIND_OVERRIDE]
        elsif pred
          [pred.location.to_s, FROM_KIND_EVENT]
        else
          [home_text, FROM_KIND_HOME]
        end
      )
      from_for_drive = override_from || (pred ? outgoing_last_location(pred) : home_text)

      before_entries = overrides_for(evt)[:before]
      before_legs = build_incoming_legs(evt, from_for_drive, before_entries, pred: pred, override_from: override_from)
      total_drive_secs = before_legs.sum { |leg| leg["drive_seconds"].to_i } if before_legs.all? { |leg| leg["drive_seconds"] }
      total_dwell_secs = before_entries.sum { |w| w[:dwell_seconds].to_i }
      travel_secs = total_drive_secs && (total_drive_secs + total_dwell_secs)
      travel_mins = travel_secs && (travel_secs / 60.0).ceil
      leave_at = travel_secs && (evt.start_at.to_i - (evt.arrive_early_minutes.to_i * 60) - travel_secs)

      post_to = overrides_for(evt)[:to].presence
      after_entries = overrides_for(evt)[:after]
      # Default the post-event destination to Home — the "return trip" — for a
      # plain event that isn't using outgoing trip-planning overrides (to:/
      # after:) and doesn't roll straight into a successor event (in which
      # case they drive on to it, not home). Mirror of the incoming leg, which
      # defaults its ORIGIN to Home. Skipped in backfill mode: that one-shot
      # migration only reseeds the incoming from-Home baseline, and the next
      # normal run fills the return leg without burning a Google call here.
      returning_home = post_to.blank? && after_entries.empty? && succ_id.nil? &&
        home_text.present? && !backfill?
      post_dest = post_to.presence || (returning_home ? home_text : nil)
      post_dest_kind = (
        if post_to.present?
          FROM_KIND_OVERRIDE
        elsif returning_home
          FROM_KIND_HOME
        end
      )
      after_legs = build_outgoing_legs(evt, post_dest, after_entries)
      post_drive_secs = (
        if after_legs.empty?
          nil
        elsif after_legs.all? { |leg| leg["drive_seconds"] }
          after_legs.sum { |leg| leg["drive_seconds"].to_i } + after_entries.sum { |w| w[:dwell_seconds].to_i }
        end
      )
      post_drive_mins = post_drive_secs && (post_drive_secs / 60.0).ceil
      post_arrive_at = post_drive_secs && (evt.end_at.to_i + post_drive_secs)

      travel = {
        "location_address"     => evt.metadata.dig("travel", "location_address"),
        "location_lat"         => evt.metadata.dig("travel", "location_lat"),
        "location_lng"         => evt.metadata.dig("travel", "location_lng"),
        "location_fingerprint" => evt.metadata.dig("travel", "location_fingerprint"),
        "travel_from"          => from_text,
        "travel_from_kind"     => from_kind,
        "travel_seconds"       => travel_secs,
        "travel_minutes"       => travel_mins,
        # Only emit per-leg breakdown when there's an actual chain of stops
        # (waypoints present) — a solo drive is already captured in
        # travel_seconds and the FE can render it as a single band.
        "before_legs"          => (before_legs if before_entries.any?),
        "chain_predecessor_id" => pred_id,
        "chain_successor_id"   => succ_id,
        "chain_head_id"        => head_for[evt.id],
        # Predecessor's end_at gives the calendar the upper bound to extend
        # the travel band to, since chain bands fill the GAP between two
        # events visually rather than just rendering the drive minutes.
        "chain_prev_end_at"    => (pred&.end_at&.to_i if pred),
        "leave_at"             => leave_at,
        "post_travel_to"       => post_dest,
        "post_travel_to_kind"  => post_dest_kind,
        "post_travel_seconds"  => post_drive_secs,
        "post_travel_minutes"  => post_drive_mins,
        "post_arrive_at"       => post_arrive_at,
        "after_legs"           => (after_legs if after_entries.any?),
        "overrides"            => overrides_for(evt).transform_keys(&:to_s),
        "travel_by"            => travel_mode_for(evt).to_s,
      }
      fp = input_fingerprint(evt, all_events, travel)
      stored_fp = evt.metadata.dig("travel", "input_fingerprint")
      return if stored_fp.present? && stored_fp == fp

      travel["input_fingerprint"] = fp
      write_metadata(evt, travel.compact)

      maybe_notify_chain_flip(evt, [prev_pred_id, prev_succ_id], [pred_id, succ_id])
    end

    # When an occurrence's chain pointers change (linked ↔ unlinked, or
    # re-linked to a different neighbour), spell 388 ("Agenda Travel
    # Schedule") needs to re-evaluate which vows this item should have.
    # write_metadata uses update_columns to avoid recursive self-fire, which
    # also bypasses after_commit — so we emit an explicit :agenda_item
    # :updated here for the case where spell 388's downstream state needs to
    # update. Fingerprint short-circuit already guarantees we only land here
    # when something materially changed; this just narrows the broadcast to
    # chain-state flips so we don't re-cast spell 388 on every pure
    # travel-seconds tweak.
    #
    # BOTH pointers, not just the predecessor. Spell 388 keys prepare/go/refresh
    # off `chain_predecessor_id` and the drive-home vow off
    # `chain_successor_id` — it REMOVES the drive-home while a successor exists.
    # An item that only loses its successor therefore has a nav-home to
    # re-create and, watching the predecessor alone, was never told to. Marking
    # the following event `bike` is exactly that shape: the ride breaks the
    # link, and the event before it would have been left with no drive home.
    def maybe_notify_chain_flip(evt, prev_ids, new_ids)
      return if prev_ids == new_ids

      ::Arcana.invoke(@user, :agenda_item, evt.with_arcana_attrs(action: :updated))
    end

    # Walks the incoming travel chain: from_for_drive → before[0] → … → event.
    # Returns an array of legs, each `{ "from", "to", "drive_seconds",
    # "dwell_seconds" }`. The final leg's `dwell_seconds` is 0 (the event
    # itself isn't "dwell"). Returns the legs even with nil drive seconds in
    # them — the caller decides how to treat a partially-computed chain.
    #
    # Backfill optimisation only applies when there are NO before: waypoints
    # and no override_from / pred — that's the "cached symmetric drive from
    # home" shortcut that spell 388 originally seeded.
    def build_incoming_legs(evt, from_for_drive, before_entries, pred:, override_from:)
      event_to = incoming_first_location(evt) if before_entries.empty?
      event_to ||= resolved_location(evt) || evt.location.to_s

      legs = []
      cursor_from = from_for_drive

      before_entries.each do |entry|
        loc = entry[:location].to_s
        next if loc.empty?

        drive_secs = leg_drive_seconds(cursor_from, loc, evt.start_at, mode: distance_mode_for(evt))
        legs << {
          "from"          => cursor_from,
          "to"            => loc,
          "drive_seconds" => drive_secs,
          "dwell_seconds" => entry[:dwell_seconds].to_i,
        }
        cursor_from = loc
      end

      # Final leg into the event itself
      drive_secs = (
        if same_place?(cursor_from, event_to)
          0
        elsif before_entries.empty? && backfill? && pred.nil? && override_from.nil?
          cached_travel_seconds(evt)
        else
          @resolver.travel_seconds(
            cursor_from,
            event_to,
            at:   evt.start_at,
            mode: distance_mode_for(evt),
          )
        end
      )
      legs << {
        "from"          => cursor_from,
        "to"            => event_to,
        "drive_seconds" => drive_secs,
        "dwell_seconds" => 0,
      }
      legs
    end

    # Walks the outgoing chain: event → after[0] → … → post_dest, where
    # post_dest is the `to:` override OR the default Home return trip (see
    # persist_event). Returns the same leg shape as build_incoming_legs.
    # Empty array when there's no destination AND no after: waypoints.
    #
    # The first leg is DRIVEN from the event's resolved address, the same one
    # the incoming leg drove to: a casual name ("Dayne's") handed to Distance
    # Matrix can land anywhere it likes. `cursor_from` stays the typed text,
    # for the leg labels and the same-place check against `to:`.
    def build_outgoing_legs(evt, post_dest, after_entries)
      return [] if post_dest.blank? && after_entries.empty?

      legs = []
      cursor_from = evt.location.to_s
      drive_from = resolved_location(evt) || cursor_from
      mode = distance_mode_for(evt)

      after_entries.each do |entry|
        loc = entry[:location].to_s
        next if loc.empty?

        drive_secs = leg_drive_seconds(drive_from, loc, evt.end_at, mode: mode, label_from: cursor_from)
        legs << {
          "from"          => cursor_from,
          "to"            => loc,
          "drive_seconds" => drive_secs,
          "dwell_seconds" => entry[:dwell_seconds].to_i,
        }
        cursor_from = loc
        drive_from = loc
      end

      if post_dest.present?
        drive_secs = leg_drive_seconds(drive_from, post_dest, evt.end_at, mode: mode, label_from: cursor_from)
        legs << {
          "from"          => cursor_from,
          "to"            => post_dest,
          "drive_seconds" => drive_secs,
          "dwell_seconds" => 0,
        }
      end
      legs
    end

    # `label_from` is the typed origin the same-place check compares, when the
    # leg is driven from a resolved address rather than from that text.
    def leg_drive_seconds(from_text, to_text, at, mode: :driving, label_from: from_text)
      return 0 if same_place?(label_from, to_text)

      @resolver.travel_seconds(from_text, to_text, at: at, mode: mode)
    end

    def input_fingerprint(evt, _all_events, travel)
      payload = {
        loc:       evt.location.to_s,
        nav:       evt.travel_nav_address.to_s,
        start:     evt.start_at.to_i,
        end:       evt.end_at&.to_i,
        early:     evt.arrive_early_minutes.to_i,
        overrides: travel["overrides"],
        by:        travel["travel_by"],
        chain:     [travel["chain_predecessor_id"], travel["chain_successor_id"]],
        from:      travel["travel_from"],
        drive:     travel["travel_seconds"],
        post:      [travel["post_travel_to"], travel["post_travel_to_kind"], travel["post_travel_seconds"]],
        home:      home_text,
      }
      ::Digest::SHA256.hexdigest(payload.to_json)
    end

    # ----- metadata write helpers ---------------------------------------------

    # Bypasses the AgendaItem after_commit (per metadata_only_change?) by
    # using update_columns. Avoids the re-entry that would otherwise have
    # this worker fire itself recursively.
    def merge_travel_metadata(evt, **changes)
      current = (evt.metadata["travel"] || {}).merge(changes.stringify_keys)
      new_meta = evt.metadata.merge("travel" => current)
      apply_metadata!(evt, new_meta)
      propagate_to_schedule(evt, current)
    end

    # Pass `nil` for `travel_hash` to fully clear the travel key for events
    # that have dropped out of the chain.
    def write_metadata(evt, travel_hash)
      new_meta = evt.metadata.except("travel")
      new_meta = new_meta.merge("travel" => travel_hash) if travel_hash.present?
      apply_metadata!(evt, new_meta)
      propagate_to_schedule(evt, travel_hash) if travel_hash.present?
    end

    # Mirror two distinct slices of an item's travel hash onto its parent
    # schedule. The schedule is the cache that lets a recurring event
    # (TMS every weekday, etc.) avoid a Google Distance Matrix call per
    # occurrence — phantoms inherit travel_minutes from it.
    #
    # STATIC keys describe WHERE the event is and are stable across every
    # occurrence — always safe to mirror.
    #
    # BASELINE keys describe the from-Home drive cost. They're only safe
    # to mirror when THIS occurrence is itself the from-Home baseline —
    # i.e. travel_from_kind == "home" AND no before: waypoints. A chained
    # occurrence (travel_from_kind == "event", chain_predecessor_id set)
    # has travel_seconds reflecting the chain, not the schedule's intrinsic
    # from-Home cost, and propagating it would poison every future
    # materialization with that chain's 0/short value.
    #
    # POST keys mirror ONLY the default return-home leg (post_travel_to_kind
    # == "home", no after: waypoints) — that event→Home cost is a stable
    # schedule property, so recurring phantoms can render the return band. The
    # `to:` / `after:` override variants stay per-occurrence and are NOT
    # mirrored. post_travel_to (address) and post_arrive_at (epoch) are also
    # per-occurrence and excluded — phantoms recompute the arrive epoch from
    # their own end + post_travel_minutes.
    STATIC_SCHEDULE_KEYS = %w[
      location_address location_lat location_lng location_fingerprint
    ].freeze
    private_constant :STATIC_SCHEDULE_KEYS

    BASELINE_SCHEDULE_KEYS = %w[
      travel_from travel_from_kind travel_seconds travel_minutes
    ].freeze
    private_constant :BASELINE_SCHEDULE_KEYS

    POST_BASELINE_SCHEDULE_KEYS = %w[
      post_travel_to_kind post_travel_seconds post_travel_minutes
    ].freeze
    private_constant :POST_BASELINE_SCHEDULE_KEYS

    def propagate_to_schedule(evt, travel_hash)
      schedule = evt.agenda_schedule
      return unless schedule

      # An occurrence travelled differently from its series (one walked to, on
      # a series driven to) measures a leg the other dates don't take, so only
      # where the event IS gets mirrored from it.
      by = travel_hash["travel_by"]
      same_trip = by.blank? || by == schedule.travel_mode.to_s
      static = travel_hash.slice(*STATIC_SCHEDULE_KEYS).compact
      baseline = {}
      post = {}
      if same_trip
        baseline = travel_hash.slice(*BASELINE_SCHEDULE_KEYS).compact if baseline_eligible?(travel_hash)
        post = travel_hash.slice(*POST_BASELINE_SCHEDULE_KEYS).compact if post_baseline_eligible?(travel_hash)
      end
      slice = static.merge(baseline).merge(post)
      return if slice.empty?

      current_sched_travel = schedule.metadata["travel"] || {}
      next_sched_travel = current_sched_travel.merge(slice)
      return if current_sched_travel == next_sched_travel

      new_meta = schedule.metadata.merge("travel" => next_sched_travel)
      schedule.update_columns(metadata: new_meta, updated_at: Time.current)
    end

    # True when this occurrence's travel cost is the schedule's intrinsic
    # from-Home baseline — safe to write back. Chained occurrences and
    # before-waypoint occurrences have per-occurrence costs that would
    # otherwise overwrite the cached baseline for every future phantom.
    def baseline_eligible?(travel_hash)
      return false unless travel_hash["travel_from_kind"] == FROM_KIND_HOME
      return false if (travel_hash.dig("overrides", "before") || []).any?

      true
    end

    # True when this occurrence's outgoing leg is the plain return-home
    # default — the event→Home cost that's stable across every occurrence and
    # safe to cache on the schedule for phantoms. A `to:` override or any
    # after: waypoints make the outgoing cost per-occurrence, so we don't
    # mirror those.
    def post_baseline_eligible?(travel_hash)
      return false unless travel_hash["post_travel_to_kind"] == FROM_KIND_HOME
      return false if (travel_hash.dig("overrides", "after") || []).any?

      true
    end

    def apply_metadata!(evt, new_meta)
      evt.update_columns(metadata: new_meta, updated_at: Time.current)
      evt.metadata.replace(new_meta)
      # Stage the agenda for the end-of-run broadcast. `update_columns`
      # bypassed the after_commit broadcast path, so without this clients
      # would never see the chain recompute land — a cross-day move's
      # stale `chain_prev_end_at` would stick on screen until a hard
      # reload (and even that only worked if the worker's write actually
      # landed before the user reloaded).
      agenda = evt.agenda
      @touched_agendas[agenda.id] = agenda if agenda
    end

    def broadcast_touched_agendas!
      return if @touched_agendas.empty?

      ::Agenda.broadcast_changes!(@touched_agendas.values)
    end
  end
end
