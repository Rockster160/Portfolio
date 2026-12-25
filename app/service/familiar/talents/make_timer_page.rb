# A timer page is the same page the Timers app makes, at its own address, with
# the countdowns and counters it was asked for already on it.
Familiar::Talents.register(
  name:        :make_timer_page,
  summary:     "Make a timer page: a page of countdowns and counters at its own web address " \
               "(\"make me a timer page for Catan\"), and send its link.",
  roster:      ->(user) {
    user.timer_pages.listed.ordered.map { |page|
      url = Rails.application.routes.url_helpers.timer_page_url(slug: page.slug)
      "#{page.name.presence || page.slug} (#{url})"
    }
  },
  description: <<~TXT,
    Make a new timer page: a board of countdowns and counters at its own
    address, which opens in any browser and can be added to a home screen. Use
    it for "make me a timer page for game night", "a page with a 10 minute and
    a 3 minute timer", "a scoreboard page with a counter for each of us". The
    link to it comes back once it's made.

    Their pages are listed after this summary, each with its link. When they
    ask for the link to one they already have, give that link; don't make
    another.

    `countdowns` is each countdown by its name, with its length in minutes.
    `counters` is the name of each counter, comma-separated, and
    `counter_start` is where they all start when they named a number ("life
    totals at 20"). A page can start empty; they add to it from the page.
  TXT
  args:        {
    name:          { type: :string, required: true, description: "The page's name" },
    countdowns:    {
      type:        :object,
      required:    false,
      description: "Each countdown's name => its length in minutes, in order (\"Pasta\" => 10)",
    },
    counters:      { type: :string, required: false, description: "Each counter's name, comma-separated, in order" },
    counter_start: { type: :integer, required: false, description: "Where every counter starts, when they named a number" },
  },
  level:       2,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    name = payload[:name].to_s.squish
    raise "say what the page is called" if name.blank?

    countdowns = payload[:countdowns].to_h.map { |label, minutes|
      seconds = (minutes.to_f * 60).round
      raise "#{label} needs a length in minutes" unless seconds.positive?

      { name: label.to_s.squish, seconds: seconds }
    }
    counters = payload[:counters].to_s.split(",").map(&:squish).compact_blank
    stem = name.parameterize.presence || SecureRandom.hex(4)
    taken = ctx.user.timer_pages.pluck(:slug).to_set
    # The slug IS the address, so a second "Catan" is catan-2 rather than a refusal.
    slug = ([stem] + (2..).lazy.map { |n| "#{stem}-#{n}" }.first(taken.size + 1)).find { |free|
      taken.exclude?(free)
    }
    {
      summary:  "Make the #{name} timer page?",
      resolved: {
        name:          name,
        slug:          slug,
        countdowns:    countdowns,
        counters:      counters,
        counter_start: payload[:counter_start].to_i,
      },
    }
  },
  label:       ->(payload, _ctx) {
    on_it = Array(payload[:countdowns]).map { |countdown| countdown.to_h.symbolize_keys[:name] }
    on_it += Array(payload[:counters])
    { title: "#{payload[:name]} timer page", sub: on_it.join(", ") }
  },
  execute:     ->(payload, ctx) {
    user = ctx.user
    rows = (
      Array(payload[:countdowns]).map { |countdown|
        countdown = countdown.to_h.symbolize_keys
        { name: countdown[:name], kind: :countdown, duration_ms: countdown[:seconds].to_i * 1000 }
      } +
      Array(payload[:counters]).map { |counter|
        start = payload[:counter_start].to_i
        { name: counter, kind: :counter, value: start, reset_value: start }
      }
    )
    page = TimerPage.transaction {
      user.timer_pages.create!(name: payload[:name], slug: payload[:slug]).tap { |made|
        # Board order is pos_y descending, so the first one named sits at the top.
        rows.each_with_index { |row, index|
          user.timers.create!(row.merge(timer_page: made, pos_y: rows.length - index))
        }
      }
    }
    MonitorChannel.broadcast_to(user, {
      id:        :timers,
      channel:   :timers,
      timestamp: Time.current.to_i,
      data:      { reason: :page_created, page_id: page.id, server_ts: Time.current.iso8601(3) },
    })
    {
      name: page.name,
      url:  Rails.application.routes.url_helpers.timer_page_url(slug: page.slug),
    }
  },
  receipt:     ->(result, _ctx) { "Made the #{result[:name]} timer page ✓ #{result[:url]}" },
)
