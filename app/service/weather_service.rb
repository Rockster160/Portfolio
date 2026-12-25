# Fetches + formats compact weather for chat surfaces (the familiar's Today briefing,
# the check_weather talent, the familiar_weather endpoint). The parsed payload is
# cached ~15 min so we never bill OpenWeather per turn - weather doesn't move
# faster than the dashboard's own 10-minute refresh, and one fetch feeds both
# the current summary and the week outlook. Never raises: returns nil on any
# failure so a weather hiccup can't break a familiar's turn.
module WeatherService
  module_function

  # Home coords the dashboard already uses.
  HOME_LAT  = 40.4805
  HOME_LNG  = -111.9982
  CACHE_TTL = 15.minutes

  # How old the shared forecast may be before we stop trusting it and fetch our
  # own. Generous next to the Weather Refresh spell's hourly cadence, so one
  # missed run doesn't cost a billed fetch - but a feeder that has actually
  # stopped doesn't leave the familiar quoting yesterday's weather either.
  SHARED_TTL = 3.hours

  # Cached, parsed onecall payload (or nil). Match the AddressBook/traveltime
  # convention: never bill an external API from dev/test.
  def data(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    shared(lat, lng, user) || own(lat, lng)
  end

  # The forecast the hourly Weather Refresh spell already fetched. Reading it
  # costs nothing and bills nobody, so it comes first and works in every
  # environment - and it means the familiar, Arcana and the dashboard are all quoting the
  # same numbers instead of three independently-timed fetches.
  #
  # Home only: the crystal holds one location, and a named place still has to be
  # looked up.
  #
  # THE HOUSEHOLD'S, falling back to the person's own. It read only the calling
  # user's crystal, and the Weather Refresh spell belongs to ONE user - so nobody
  # else in the house has a crystal to read. Three morning briefings then go out
  # half an hour apart quoting different figures: one off the crystal and the rest
  # off their own live fetches, each billed a new forecast as the day moves.
  #
  # Same numbers for everyone is the whole point of a shared read, and it is
  # sound here for the same reason the coordinates are: this crystal is the HOME
  # point (see the `home?` guard above), which is one place for the whole
  # household. See reference_weather_home_is_one_point for the part of that
  # which is still open - the home itself is hardcoded.
  def shared(lat, lng, user)
    return nil unless home?(lat, lng)

    [user, ::User.me].compact.uniq.filter_map { |reader| held_forecast(reader) }.first
  end

  def held_forecast(user)
    crystal = user&.crystals&.dig(:weather)
    return nil if crystal.blank?

    fetched_at = crystal[:fetched_at].presence&.then { |at| ::Time.zone.parse(at.to_s) }
    return nil if fetched_at.nil? || fetched_at < SHARED_TTL.ago

    crystal[:forecast].presence&.deep_stringify_keys
  rescue StandardError => e
    Rails.logger.warn("[WeatherService] shared read: #{e.class}: #{e.message}")
    nil
  end

  def own(lat, lng)
    return nil unless Rails.env.production?

    key = ENV["WEATHER_APIKEY"].to_s
    return nil if key.empty?

    Rails.cache.fetch("weather_data(#{lat.round(2)},#{lng.round(2)})", expires_in: CACHE_TTL) {
      fetch(lat, lng, key)
    }
  rescue StandardError => e
    Rails.logger.warn("[WeatherService] #{e.class}: #{e.message}")
    nil
  end

  def home?(lat, lng)
    lat.to_f.round(2) == HOME_LAT.round(2) && lng.to_f.round(2) == HOME_LNG.round(2)
  end

  # One-line current + today read ("currently 72°F, clear. today high 88 / low 61.").
  def summary(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    payload = data(lat: lat, lng: lng, user: user)
    payload && format_summary(payload)
  end

  # Short list of the notable-weather days coming this week ("rain Tue & Thu,
  # windy Fri"), or nil if the week's unremarkable. Not a full forecast - just
  # the days worth a heads-up.
  def week_outlook(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    payload = data(lat: lat, lng: lng, user: user)
    payload && format_week_outlook(payload)
  end

  # Today's one notable label ("windy", "storms", "snow", "rain"), or nil for an
  # ordinary day. Same vocabulary the week outlook uses.
  #
  # `summary` carries the temperature, the sky and the rain odds, and has never
  # carried wind at all - so a day of 40mph gusts reaches a chat surface reading
  # "currently 71°F, clear". This is the one thing the summary can miss whole.
  def today_notable(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    payload = data(lat: lat, lng: lng, user: user)
    today   = payload && Array(payload["daily"]).first
    today && day_notable(today)
  end

  # The bare figures behind `summary`, for a caller that has to COMPOSE a
  # sentence rather than hand the prose over. Familiar::Oracle::Turn puts the high and
  # the low onto a briefing that went out without them, and it can't do that off
  # a formatted string it would have to parse back apart.
  def today_figures(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    payload = data(lat: lat, lng: lng, user: user)
    today   = payload && Array(payload["daily"]).first
    return nil if today.blank?

    {
      high:    today.dig("temp", "max")&.round,
      low:     today.dig("temp", "min")&.round,
      rain:    (today["pop"].to_f * 100).round,
      notable: day_notable(today),
    }
  end

  # Today and the six days after it, one hash per day, for a caller that lays
  # the week out itself rather than reading it as a sentence. `date` is in the
  # forecast location's own timezone, the same way `format_week_outlook` names
  # its days.
  def week_days(lat: HOME_LAT, lng: HOME_LNG, user: nil)
    payload = data(lat: lat, lng: lng, user: user)
    return [] if payload.blank?

    offset = payload["timezone_offset"].to_i
    Array(payload["daily"]).first(7).map { |day|
      {
        date:    Time.at(day["dt"].to_i + offset).utc.to_date,
        high:    day.dig("temp", "max")&.round,
        low:     day.dig("temp", "min")&.round,
        rain:    (day["pop"].to_f * 100).round,
        sky:     day.dig("weather", 0, "main").to_s.presence,
        clouds:  day["clouds"].to_i,
        notable: day_notable(day),
      }
    }
  end

  def fetch(lat, lng, key)
    uri = URI("https://api.openweathermap.org/data/3.0/onecall")
    uri.query = URI.encode_www_form(
      lat:     lat,
      lon:     lng,
      units:   :imperial,
      # Keep `hourly` — the familiar's plunge advisor reads per-hour rain timing +
      # cloud cover from it (Familiar::PlungeAdvisor). `current` + `daily` still
      # power summary/week_outlook; hourly is additive.
      exclude: "minutely,alerts",
      lang:    :en,
      appid:   key,
    )
    res = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |http|
      http.get(uri.request_uri)
    }
    return nil unless res.is_a?(Net::HTTPSuccess)

    JSON.parse(res.body)
  end

  def format_summary(payload)
    cur   = payload["current"] || {}
    today = (payload["daily"] || []).first || {}
    cond  = (cur.dig("weather", 0, "description") || "").to_s
    temp  = cur["temp"].to_f.round
    feels = cur["feels_like"].to_f.round
    hi    = today.dig("temp", "max").to_f.round
    lo    = today.dig("temp", "min").to_f.round

    now = "currently #{temp}°F"
    now += ", #{cond}" unless cond.empty?
    parts = [now]
    parts << "feels like #{feels}°F" if (feels - temp).abs >= 3
    parts << "today high #{hi}°F / low #{lo}°F"
    parts << precipitation_chance(payload, today)
    parts.compact.join(". ") + "."
  end

  # The daily `pop` covers the whole day, so read in the evening it still
  # carries the morning's odds. The hours left today say what's still to come;
  # a payload without `hourly` falls back to the day's figure.
  def precipitation_chance(payload, today)
    word = day_precipitation(today)
    hours = remaining_hours_today(payload)
    return nil if hours == []

    pop = hours ? hours.map { |hour| hour["pop"].to_f }.max : today["pop"].to_f
    chance = (pop * 100).round
    return nil unless chance.positive?

    hours ? "#{chance}% chance of #{word} for the rest of today" : "#{chance}% chance of #{word} today"
  end

  # The forecast hours from now to local midnight, nil when there's no
  # `hourly` to read.
  def remaining_hours_today(payload)
    hourly = payload["hourly"]
    return nil if hourly.blank?

    offset = payload["timezone_offset"].to_i
    now = payload.dig("current", "dt")&.to_i || Time.current.to_i
    local_date = ->(seconds) { Time.at(seconds + offset).utc.to_date }
    today = local_date.call(now)
    # An hour's entry is stamped at its start, so the one now is in counts.
    hourly.select { |hour|
      at = hour["dt"].to_i
      at > now - 3600 && local_date.call(at) == today
    }
  end

  # Snow when the day's sky says so, or when it's cold enough that a chance
  # given only as a percentage would fall as snow.
  def day_precipitation(day)
    main = day.dig("weather", 0, "main").to_s
    return "snow" if main == "Snow" || freezing?(day)

    "rain"
  end

  # The middle of the day's range at or below 32°F: a 16-36°F day snows, a
  # 28-55°F day that only dips below freezing overnight rains.
  def freezing?(day)
    high = day.dig("temp", "max")
    low = day.dig("temp", "min")
    return false if high.nil? || low.nil?

    (high.to_f + low.to_f) / 2 <= 32
  end

  # Scan the next ~6 days for anything worth flagging, grouped by kind so it
  # reads naturally ("rain Tue & Thu, windy Fri"). Day names are in the
  # forecast location's own timezone (onecall's `timezone_offset`).
  def format_week_outlook(payload)
    offset = payload["timezone_offset"].to_i
    days   = Array(payload["daily"])[1, 6] || []

    groups = Hash.new { |h, k| h[k] = [] }
    days.each do |d|
      kind = day_notable(d)
      next unless kind

      groups[kind] << Time.at(d["dt"].to_i + offset).utc.strftime("%a")
    end
    return nil if groups.empty?

    # Most notable first.
    %w[snow storms rain windy].filter_map { |kind|
      "#{kind} #{join_days(groups[kind])}" if groups[kind].any?
    }.join(", ")
  end

  # The single most-notable label for a day, or nil. Precip beats wind.
  def day_notable(day)
    main = day.dig("weather", 0, "main").to_s
    pop  = day["pop"].to_f
    gust = [day["wind_gust"].to_f, day["wind_speed"].to_f].max

    return "snow" if main == "Snow"
    return "storms" if main == "Thunderstorm"
    return "rain" if %w[Rain Drizzle].include?(main)
    return day_precipitation(day) if pop >= 0.3
    return "windy" if gust >= 30

    nil
  end

  def join_days(names)
    names = names.uniq
    return names.first if names.size <= 1

    "#{names[0..-2].join(", ")} & #{names[-1]}"
  end
end
