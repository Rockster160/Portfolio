module DeliveryEvents
  # Attuned spells for the delivery list: `delivery:action:created`,
  # `:updated`, `:delivered`, `:delayed`, `:cancelled`, `:declined`.
  #
  # AmazonOrder is a cache-backed PORO, so there are no model callbacks to hang
  # these off. Every writer goes through AmazonOrder.save though — both email
  # parsers, the dashboard channel, and the familiar — so diffing what changed there
  # catches all of them at once and none of them has to remember to announce
  # itself.

  module_function

  SCOPE = :delivery

  # The statuses an order can move INTO that are news on their own. Each is its
  # own action, so "tell me if anything gets cancelled" is one attunement rather
  # than an `updated` filtered on a field.
  STATUS_ACTIONS = %i[cancelled declined].freeze

  # The fields that describe the DELIVERY. `email_ids` and `errors` are
  # bookkeeping that churns on every re-parse, and firing an `updated` because
  # an email id got appended would make the invocation useless to attune to.
  FACTS = %i[
    name
    listed_name
    full_name
    delivery_date
    time_range
    delivered
    status
    carrier
    tracking_number
    source
    custom_url
    amount
  ].freeze

  def fire!(before:, after:, user: User.me)
    return if user.nil?

    changes(index(before), index(after)).each { |action, row, was|
      # `auth: :invoke` is the default, and it's here anyway: `Arcana.invoke`
      # takes keyword args after `data`, so without a keyword to pin it the
      # payload gets read as keywords and the call dies with "Invalid keyword
      # arguments provided". Same reason ListItem passes it.
      ::Arcana.invoke(user, SCOPE, payload(action, row, was), auth: :invoke)
    }
  rescue StandardError => e
    # Announcing a write must never be able to lose it. The row is already
    # saved by the time this runs.
    Rails.logger.warn("[DeliveryEvents] #{e.class}: #{e.message}")
  end

  # Keyed by the pair that identifies a shipment. The same ASIN legitimately
  # appears under several order_ids (subscribe & save, re-orders, split
  # shipments), which is why it takes both.
  def index(list)
    Array(list).filter_map { |entry|
      row = entry.respond_to?(:serialize) ? entry.serialize : entry
      next nil unless row.is_a?(Hash)

      row = row.symbolize_keys
      [[row[:order_id].to_s, row[:item_id].to_s], row]
    }.to_h
  end

  # One event per row per save, most specific first: a package that arrived is
  # DELIVERED, not "updated, and by the way the delivered flag moved".
  def changes(before, after)
    after.filter_map { |key, row|
      was = before[key]
      next [:created, row, nil] if was.nil?
      next [:delivered, row, was] if arrived?(was, row)

      became = became_status(was, row)
      next [became, row, was] if became
      next [:delayed, row, was] if slipped?(was, row)
      next [:updated, row, was] if row.values_at(*FACTS) != was.values_at(*FACTS)

      nil
    }
  end

  def arrived?(was, now)
    !truthy?(was[:delivered]) && truthy?(now[:delivered])
  end

  # The status it moved into, when that status is one worth announcing. A
  # declined order clearing back to active is an ordinary update.
  def became_status(was, now)
    status = now[:status].to_s.presence&.to_sym
    return nil unless STATUS_ACTIONS.include?(status)
    return nil if was[:status].to_s == status.to_s

    status
  end

  # Later than it was. A date moving EARLIER is good news and an ordinary
  # update; only a slip is worth its own invocation.
  def slipped?(was, now)
    old_day = day(was[:delivery_date])
    new_day = day(now[:delivery_date])
    return false if old_day.nil? || new_day.nil?

    new_day > old_day
  end

  def truthy?(value)
    ActiveModel::Type::Boolean.new.cast(value).present?
  end

  def day(value)
    Date.parse(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  # Flat, so an attunement can filter on any of it the way it would any other
  # scope: `delivery:action:delayed`, `delivery:carrier:ups`,
  # `delivery:name:/desk/i`, `delivery:action:cancelled`.
  #
  # String keys, matching what ListItem hands over (`serialize` output) so a
  # attunement reads every scope the same way.
  def payload(action, row, was)
    {
      "action"          => action.to_s,
      "name"            => row[:name].to_s,
      "carrier"         => row[:carrier].to_s,
      "tracking_number" => row[:tracking_number].to_s,
      "delivery_date"   => row[:delivery_date].to_s,
      # Only on a slip, and it's the whole point of the event: what it WAS.
      "previous_date"   => (was[:delivery_date].to_s if action == :delayed && was),
      "delivered"       => truthy?(row[:delivered]),
      # Blank while the order is active; otherwise `cancelled` or `declined`.
      "status"          => row[:status].to_s,
      # What it was before this event, so an attunement can tell a declined order
      # that cleared from one that never had a problem.
      "previous_status" => (was[:status].to_s if was && was[:status].to_s != row[:status].to_s),
      "time_range"      => row[:time_range].to_s,
      "source"          => row[:source].to_s,
      "amount"          => row[:amount],
      "order_id"        => row[:order_id].to_s,
      "item_id"         => row[:item_id].to_s,
      "url"             => row[:url].to_s,
    }.compact
  end
end
