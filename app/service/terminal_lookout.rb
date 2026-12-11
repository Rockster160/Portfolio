# Ephemeral, connection-scoped registry of lookouts kept from the terminal.
#
# The terminal helper subscribes to MonitorChannel with an attunement and asks the
# server to notify it the next time an invocation matching that attunement fires -
# written in the SAME attunement syntax the 70-odd spells use and matched by
# the same ::Arcana::AttunementMatch code, so `hass-sensor:location:doorbell` means
# exactly what it means in a spell.
#
# Unlike a Lookout this is NOT persisted: it lives only as long as the
# terminal stays connected. Registrations sit in Rails.cache (Redis in prod, so
# the Sidekiq process that invokes and the cable process the terminal
# is attached to share one registry) and each carries an `expires_at`. The
# terminal heartbeats to keep its lease alive; a dropped connection simply lets
# the lease lapse and the lookout falls out on the next prune.
module TerminalLookout
  module_function

  # One global key, read once per invocation - the same cost profile as
  # Familiar::LookoutMatcher's scope cache. Terminal lookouts are rare and
  # short-lived, so the whole registry is tiny; a single key sidesteps having
  # to enumerate per-user keys just to know which scopes anything is attuned to.
  CACHE_KEY = "terminal_lookout:registry".freeze
  # The key's own TTL is a backstop against a leaked registry; individual
  # leases (LEASE) are what actually expire a lookout between heartbeats.
  TTL = 10.minutes
  LEASE = 60 # seconds a registration survives without a heartbeat

  def register(user, lookout_id, attunement)
    return if user.nil? || lookout_id.blank? || attunement.blank?

    scope = ::Arcana::AttunementMatch.scope_of(attunement)
    update { |reg|
      reg[key(user, lookout_id)] = {
        user_id:    user.id,
        lookout_id: lookout_id.to_s,
        attunement: attunement.to_s,
        scope:      scope,
        expires_at: lease_until,
      }
    }
    scope
  end

  def heartbeat(user, lookout_id)
    return if user.nil? || lookout_id.blank?

    update { |reg|
      entry = reg[key(user, lookout_id)]
      reg[key(user, lookout_id)] = entry.merge(expires_at: lease_until) if entry
    }
  end

  def unregister(user, lookout_id)
    return if user.nil? || lookout_id.blank?

    update { |reg| reg.delete(key(user, lookout_id)) }
  end

  # Called from ::Arcana::Casting.invoke for EVERY invocation. One cache read, then
  # bail unless a live terminal is actually keeping a lookout on this user + scope.
  def dispatch(user, scope, invoke_data)
    return if user.nil?

    reg = registry
    return if reg.empty?

    scope = scope.to_s
    now = ::Time.current.to_i
    live = reg.values.select { |entry|
      entry[:user_id] == user.id && entry[:scope] == scope && entry[:expires_at].to_i > now
    }
    return if live.empty?

    live.each { |lookout|
      next unless ::Arcana::AttunementMatch.call(lookout[:attunement], scope, invoke_data)

      broadcast!(user, lookout, scope, invoke_data)
    }
  rescue StandardError => e
    # A terminal lookout must never take down the invocation it rides on.
    Rails.logger.warn("[TerminalLookout] dispatch failed: #{e.class}: #{e.message}")
  end

  def broadcast!(user, lookout, scope, invoke_data)
    ::MonitorChannel.broadcast_to(user, {
      id:         :"terminal-lookout",
      type:       :hit,
      lookout_id: lookout[:lookout_id],
      attunement: lookout[:attunement],
      scope:      scope,
      timestamp:  ::Time.current.to_i,
      data:       preview(invoke_data),
    })
  end

  # A compact, JSON-safe glimpse of the payload for the terminal to print.
  # Invocations arrive as a Hash (built by a spell) or as the record itself (model
  # sourced, carrying derived fields in cast_attrs) - flatten either to a
  # small stringified hash, matching how Familiar::LookoutMatcher normalizes.
  def preview(invoke_data)
    hash = (
      if invoke_data.is_a?(::Hash)
        invoke_data
      elsif invoke_data.respond_to?(:cast_attrs)
        base = invoke_data.respond_to?(:attributes) ? invoke_data.attributes : {}
        base.merge(invoke_data.cast_attrs || {})
      else
        {}
      end
    )
    hash.to_h.first(20).to_h.deep_stringify_keys.transform_values { |v|
      v.is_a?(::String) ? v.first(200) : v
    }
  rescue StandardError
    {}
  end

  def registry
    Rails.cache.read(CACHE_KEY) || {}
  end

  # Read-modify-write of the single registry key. Concurrent writers can race
  # here, but terminal lookouts are rare and the heartbeat re-adds within LEASE,
  # so a clobbered entry self-heals within a heartbeat interval. Every write
  # also prunes expired leases so a dropped connection can't leak forever.
  def update
    reg = registry
    yield(reg)
    now = ::Time.current.to_i
    reg.reject! { |_key, entry| entry[:expires_at].to_i <= now }
    Rails.cache.write(CACHE_KEY, reg, expires_in: TTL)
  end

  def key(user, lookout_id)
    "#{user.id}:#{lookout_id}"
  end

  def lease_until
    ::Time.current.to_i + LEASE
  end
end
