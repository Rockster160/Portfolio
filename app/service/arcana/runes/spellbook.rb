class Arcana::Runes::Spellbook < Arcana::Runes::Base
  # Every hardcoded case below ALSO needs a companion `sigil(...)` spell
  # declaring its signature (see spell 99, `distance`, whose body is a single
  # comment). The case here is what actually runs — it returns before the
  # sigil lookup — but `Spell.schema` builds the editor's [Spellbook] block
  # purely from the user's enabled sigil spells, so without one the Arcana
  # editor reports the method doesn't exist and can drop the line on save.
  def transmute(value)
    value
  end

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :distance
      if @casting.user.me?
        # The optional fourth argument is how they get there - a travel choice
        # such as an item's `travel_mode`, or a mode name. A walk is measured
        # on foot; anything else, or nothing, is measured on the road.
        from, to, at, mode = evalargs(line.args)
        return @casting.user.address_book.traveltime_seconds(
          to,
          from.presence,
          at:   at.presence,
          mode: mode,
        )
      end
    when :refresh_travel_time
      return refresh_travel_time(evalargs(line.args).first)
    when :travel
      return ::TravelResolver.record(evalargs(line.args).first, user: @casting.user) if @casting.user.me?
    when :suite_on_arrival
      return ::SuiteOnArrival.call(evalargs(line.args).first, user: @casting.user) if @casting.user.me?
    when :ups_package
      return ups_package(evalargs(line.args).first) if @casting.user.me?
    when :wayfair_package
      return wayfair_package(evalargs(line.args).first) if @casting.user.me?
    when :usps_package
      return usps_package(evalargs(line.args).first) if @casting.user.me?
    end

    spell = @casting.user.spells.active.enabled.sigils.by_method_name(line.methodname).take
    raise ::Arcana::CastError, "Undefined Method #{line.methodname}" if spell.blank?

    input_data = build_sigil_params(line.args)
    called = spell.execute(
      input_data, broadcast_spell: @casting.broadcast_spell,
      auth: :exec, auth_id: @casting.spell&.id, invoked_scope: :exec
    )
    error = called&.ctx&.dig(:error).presence
    @casting.inner_failure!(error) if error
    called&.result
  end

  # Force a re-resolve of an event's location + drive time and re-run the
  # day's chain detection. User's spell calls this at whatever cadence
  # they like (e.g. 15 min before leave) — no scheduling assumptions here.
  def refresh_travel_time(item_ref)
    item = resolve_agenda_item(item_ref)
    return nil unless item

    ::AgendaTravelChain.refresh_for(item)
    item.reload
    item.metadata["travel"] || {}
  end

  # A forwarded UPS text, handed over by the phone's `ups` invocation. Parses
  # it and either back-fills the delivery it belongs to or opens a new one —
  # a text that only carries a tracking number has nothing to connect on, and
  # the resulting row (named for the tracking number) is exactly the placeholder
  # the user renames from the dashboard.
  #
  # Returns the serialized delivery, or nil when the text isn't a UPS package
  # notification at all (a digest, or something that just mentions UPS).
  def ups_package(text)
    item = ::UpsSmsParser.parse(text.to_s, user: @casting.user)
    return nil unless item

    item.serialize
  end

  # A forwarded Wayfair text, handed over by the phone's `wayfair` invocation.
  # Same deal as `ups_package`, except Wayfair sends no tracking number — the
  # delivery is tracked by its product name and the order's short link.
  #
  # Returns nil for anything that isn't a shipment update (Wayfair's marketing
  # texts carry a wayfair.com link too).
  def wayfair_package(text)
    item = ::WayfairSmsParser.parse(text.to_s, user: @casting.user)
    return nil unless item

    item.serialize
  end

  # A USPS mail off the personal Gmail, kept by the Mac watcher and handed over
  # by the `mail` invocation. A tracking email updates the one package it names,
  # while an Informed Delivery digest can list several, so this always answers
  # with a list.
  #
  # Empty when the mail carries no tracking number: USPS marketing, or a digest
  # holding nothing but letters.
  def usps_package(email_ref)
    email = email_ref.is_a?(::Email) ? email_ref : @casting.user.emails.find_by(id: email_ref)
    return [] if email.blank?

    items = ::UspsEmailParser.parse(email)
    return [] unless items

    Array.wrap(items).map(&:serialize)
  end

  private

  def resolve_agenda_item(value)
    return value if value.is_a?(::AgendaItem)

    hash = @casting.transmute(value, :Hash)
    id = hash[:id] || hash["id"]
    return nil if id.blank?

    ::AgendaItem.locate_for_user(id, @casting.user)
  end

  def build_sigil_params(args)
    content = args.flatten.select { |a| a.is_a?(::Arcana::Parser) }
    named_args = content.select { |p|
      p.objname == :Keyword && p.methodname.to_s.match?(/\A[a-z_]/)
    }

    if named_args.present? && named_args.length == content.length
      named_args.each_with_object({}) { |parser, hash|
        hash[parser.methodname.to_s] = @casting.execute_block(parser)
      }
    else
      { params: evalargs(args) }
    end
  end
end
