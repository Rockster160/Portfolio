# What is under way right now and has a known end, for the phone's Progress widget:
#
# - the print on the 3D printer, timed by the slicer's estimate from its start event;
# - each armed archetype timer switched to show its progress, running from when its
#   "Armed while" began to when it goes off (a nap counting down to waking up);
# - each bar a spell put up with `Progress.set`.
#
# Every item names its `source`, which is what a widget's "Show" setting picks from
# (`sources`): the printer, one tracked thing, or one spell bar by name.
#
# An item stays after its end until whatever it was waiting on actually happens (the
# printer reports the finish, the form moves on), so a long print or a late wake-up reads
# as running over rather than vanishing early.
module InProgress
  module_function

  PRINT_DAYS = 2
  PRINTS = :print

  # `only` is a list of sources to keep; empty keeps everything.
  def items(user, only: [])
    only = Array.wrap(only).compact_blank.map(&:to_s)
    all = prints(user) + timers(user) + bars(user)
    all = all.select { |item| item[:source].to_s.in?(only) } if only.any?
    all.sort_by { |item| item[:ends_at] }
  end

  # Everything a widget can be set to show, whether or not it's running now.
  def sources(user)
    printer = (
      if user.action_events.exists?(name: ::Familiar::PrintHistory::OUTCOMES[:start].to_s)
        [{ id: PRINTS, name: "Prints", icon: "sf:printer.fill" }]
      else
        []
      end
    )
    instances = ::Instance.where(user: user).includes(:archetype).order(:name)
    tracked = instances.filter_map { |instance|
      next unless instance.spec.timers.any? { |timer| timer["progress"] }

      { id: instance_source(instance), name: instance.name, icon: "sf:hourglass" }
    }
    bars = user.progress_bars.order(:title).map { |bar|
      { id: bar_source(bar), name: bar.title, icon: bar.icon }.compact
    }
    printer + tracked + bars
  end

  def wire(item)
    item.merge(starts_at: item[:starts_at].iso8601, ends_at: item[:ends_at].iso8601).compact
  end

  # The printer runs one job at a time, so only the newest start still waiting on its
  # finish counts. PrintHistory gives up on one well past its estimate.
  def prints(user)
    run = ::Familiar::PrintHistory.runs_for(user, PRINT_DAYS).find { |candidate|
      candidate[:outcome] == :running && candidate[:seconds].to_f.positive?
    }
    return [] if run.nil?

    [{
      key:       "print-#{run[:started].to_i}",
      source:    PRINTS,
      title:     run[:name],
      icon:      "sf:printer.fill",
      starts_at: run[:started],
      ends_at:   run[:started] + run[:seconds].to_f.seconds,
    }]
  end

  def timers(user)
    ::Instance.where(user: user).includes(:archetype).flat_map { |instance| timer_items(instance) }
  end

  def timer_items(instance)
    spec = instance.spec
    spec.timers.filter_map { |timer|
      next unless timer["progress"] && !timer["disabled"]

      record = instance.data.dig("timers", timer["name"]).to_h
      next if record["skipped"]

      ends_at = parse(record["at"])
      starts_at = armed_since(instance, spec, timer["while"])
      next if ends_at.nil? || starts_at.nil? || starts_at >= ends_at

      {
        key:       "timer-#{instance.id}-#{timer["name"]}",
        source:    instance_source(instance),
        title:     [instance.name, timer["while"]].compact_blank.join(" "),
        icon:      "sf:hourglass",
        color:     form_color(spec, timer["while"]),
        starts_at: starts_at,
        ends_at:   ends_at,
      }
    }
  end

  def bars(user)
    user.progress_bars.showing.map { |bar|
      {
        key:       "bar-#{bar.key}",
        source:    bar_source(bar),
        title:     bar.title,
        icon:      bar.icon.presence || "sf:hourglass",
        color:     bar.color,
        starts_at: bar.starts_at,
        ends_at:   bar.ends_at,
      }
    }
  end

  def instance_source(instance) = "instance:#{instance.id}"
  def bar_source(bar) = "bar:#{bar.key}"

  # When "Armed while" last became true: the form's `since` while the instance is in it,
  # the sign's while it holds, or the instance's creation for a timer armed always.
  def armed_since(instance, spec, condition)
    return instance.created_at if condition.blank?

    if spec.form?(condition)
      record = instance.data.dig("forms", spec.enchantment_of(condition).to_s).to_h
      return record["form"] == condition ? parse(record["since"]) : nil
    end

    record = instance.data.dig("signs", condition).to_h
    record["holds"] == true ? parse(record["since"]) : nil
  end

  def form_color(spec, condition)
    return nil unless spec.form?(condition)

    forms = spec.enchantment(spec.enchantment_of(condition)).to_h["forms"]
    Array.wrap(forms).find { |form| form["name"] == condition }&.dig("color").presence
  end

  def parse(value)
    value.present? ? ::Time.zone.parse(value.to_s) : nil
  rescue ArgumentError
    nil
  end
end
