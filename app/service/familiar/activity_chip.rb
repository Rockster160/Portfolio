module Familiar
  # The small "✓ Called Print Again" pill in the thread: the durable record that
  # something really ran.
  #
  # ProposalBuilder posts one for every level-1 talent it executes, off the
  # talent's `receipt`. A talent that settles INSIDE the turn never reaches ProposalBuilder
  # (see Familiar::Talents#answers?), so if it changed something in the world it has
  # to leave its own — prose is the one thing we can't take at face value, and a
  # print that started needs a trace that isn't a sentence the model wrote.
  module ActivityChip
    module_function

    # Inside this, a chip for something that worked is kept as a record but
    # stays out of the thread: a programmed button press is the whole request,
    # and only a step that failed is worth reading (see Familiar::Commands.run!).
    def quietly(quiet)
      was = Thread.current[:familiar_quiet_chips]
      Thread.current[:familiar_quiet_chips] = quiet
      yield
    ensure
      Thread.current[:familiar_quiet_chips] = was
    end

    def quiet?
      Thread.current[:familiar_quiet_chips] == true
    end

    def post!(conversation:, user:, talent_name:, body:, ok: true, detail: nil, payload: {})
      hidden = ok && quiet?
      chip = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        # The chip renders a leading ✓ from CSS and receipts tend to end with
        # one of their own, which together read "✓ Called Print Again ✓".
        body:         body.to_s.sub(/\s*[✓✔]\s*\z/, ""),
        metadata:     {
          "kind"        => "familiar_activity",
          "talent_name" => talent_name.to_s,
          "ok"          => ok,
          "detail"      => detail.presence,
          "payload"     => payload.to_h.transform_keys(&:to_s),
          "hidden"      => (true if hidden),
        }.compact,
        delivered_at: Time.current,
      )
      broadcast(user, chip) unless hidden
      chip
    rescue StandardError => e
      # A missing receipt is a gap in the record, never a reason to fail the
      # action it was reporting — that already happened.
      Rails.logger.warn("[Familiar::ActivityChip] #{talent_name} chip failed: #{e.class}: #{e.message}")
      nil
    end

    def broadcast(user, chip)
      MonitorChannel.broadcast_to(user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :message, message: chip.as_wire },
      })
    rescue StandardError => e
      Rails.logger.warn("[Familiar::ActivityChip] broadcast failed: #{e.class}: #{e.message}")
    end
  end
end
