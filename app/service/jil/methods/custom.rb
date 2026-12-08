class Jil::Methods::Custom < Jil::Methods::Base
  # Every hardcoded case below ALSO needs a companion `function(...)` task
  # declaring its signature (see task 99, `distance`, whose body is a single
  # comment). The case here is what actually runs — it returns before the
  # function lookup — but `Task.schema` builds the editor's [Custom] block
  # purely from the user's enabled function tasks, so without one the Jil
  # editor reports the method doesn't exist and can drop the line on save.
  def cast(value)
    value
  end

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :distance
      if @jil.user.me?
        # The optional fourth argument is how they get there - a travel choice
        # such as an item's `travel_mode`, or a mode name. A walk is measured
        # on foot; anything else, or nothing, is measured on the road.
        from, to, at, mode = evalargs(line.args)
        return @jil.user.address_book.traveltime_seconds(
          to,
          from.presence,
          at:   at.presence,
          mode: mode,
        )
      end
    when :refresh_travel_time
      return refresh_travel_time(evalargs(line.args).first)
    when :travel
      return ::TravelResolver.record(evalargs(line.args).first, user: @jil.user) if @jil.user.me?
    when :suite_on_arrival
      return ::SuiteOnArrival.call(evalargs(line.args).first, user: @jil.user) if @jil.user.me?
    when :ups_package
      return ups_package(evalargs(line.args).first) if @jil.user.me?
    when :wayfair_package
      return wayfair_package(evalargs(line.args).first) if @jil.user.me?
    when :usps_package
      return usps_package(evalargs(line.args).first) if @jil.user.me?
    end

    task = @jil.user.tasks.active.enabled.functions.by_method_name(line.methodname).take
    raise ::Jil::ExecutionError, "Undefined Method #{line.methodname}" if task.blank?

    input_data = build_function_params(line.args)
    task.execute(
      input_data, broadcast_task: @jil.broadcast_task,
      auth: :exec, auth_id: @jil.task&.id, trigger_scope: :exec
    )&.result
  end

  # Force a re-resolve of an event's location + drive time and re-run the
  # day's chain detection. User's Jil task calls this at whatever cadence
  # they like (e.g. 15 min before leave) — no scheduling assumptions here.
  def refresh_travel_time(item_ref)
    item = resolve_agenda_item(item_ref)
    return nil unless item

    ::AgendaTravelChain.refresh_for(item)
    item.reload
    item.metadata["travel"] || {}
  end

  # A forwarded UPS text, handed over by the phone's `ups` Jil trigger. Parses
  # it and either back-fills the delivery it belongs to or opens a new one —
  # a text that only carries a tracking number has nothing to connect on, and
  # the resulting row (named for the tracking number) is exactly the placeholder
  # the user renames from the dashboard.
  #
  # Returns the serialized delivery, or nil when the text isn't a UPS package
  # notification at all (a digest, or something that just mentions UPS).
  def ups_package(text)
    item = ::UpsSmsParser.parse(text.to_s, user: @jil.user)
    return nil unless item

    item.serialize
  end

  # A forwarded Wayfair text, handed over by the phone's `wayfair` trigger.
  # Same deal as `ups_package`, except Wayfair sends no tracking number — the
  # delivery is tracked by its product name and the order's short link.
  #
  # Returns nil for anything that isn't a shipment update (Wayfair's marketing
  # texts carry a wayfair.com link too).
  def wayfair_package(text)
    item = ::WayfairSmsParser.parse(text.to_s, user: @jil.user)
    return nil unless item

    item.serialize
  end

  # A USPS mail off the personal Gmail, kept by the Mac watcher and handed over
  # by the `mail` trigger. A tracking email updates the one package it names,
  # while an Informed Delivery digest can list several, so this always answers
  # with a list.
  #
  # Empty when the mail carries no tracking number: USPS marketing, or a digest
  # holding nothing but letters.
  def usps_package(email_ref)
    email = email_ref.is_a?(::Email) ? email_ref : @jil.user.emails.find_by(id: email_ref)
    return [] if email.blank?

    items = ::UspsEmailParser.parse(email)
    return [] unless items

    Array.wrap(items).map(&:serialize)
  end

  private

  def resolve_agenda_item(value)
    return value if value.is_a?(::AgendaItem)

    hash = @jil.cast(value, :Hash)
    id = hash[:id] || hash["id"]
    return nil if id.blank?

    ::AgendaItem.locate_for_user(id, @jil.user)
  end

  def build_function_params(args)
    content = args.flatten.select { |a| a.is_a?(::Jil::Parser) }
    named_args = content.select { |p|
      p.objname == :Keyword && p.methodname.to_s.match?(/\A[a-z_]/)
    }

    if named_args.present? && named_args.length == content.length
      named_args.each_with_object({}) { |parser, hash|
        hash[parser.methodname.to_s] = @jil.execute_block(parser)
      }
    else
      { params: evalargs(args) }
    end
  end
end
