module AgendasHelper
  # The kinds of item a calendar holds, as the person can make them.
  def agenda_item_kinds
    feature?(:invoke) ? [:task, :event, :invocation] : [:task, :event]
  end

  # Day's title: "Mon, Dec 21", with the year once it isn't this one. agenda/list_view.js writes
  # the same when it moves to another day.
  def agenda_day_title(date)
    date.strftime(date.year == Date.current.year ? "%a, %b %-d" : "%a, %b %-d, %Y")
  end

  # The 7-day list's title: the first day and the last of the eight it shows.
  def agenda_list_title(date)
    last = date + 7.days
    "#{date.strftime("%b %-d")} – #{last.strftime(last.month == date.month ? "%-d" : "%b %-d")}"
  end

  # A section's heading in Day or the list: Today and Tomorrow while the view starts today, the
  # day's name otherwise.
  def agenda_section_label(date, offset, today)
    day = date + offset.days
    return "Today" if day == today
    return "Tomorrow" if date == today && offset == 1

    day.strftime("%A, %b %-d")
  end

  def location_is_url?(text)
    text.to_s.strip.match?(%r{\Ahttps?://}i)
  end

  # Cache key the agenda service worker stamps into its CACHE_NAME. A new bundle, or any change to
  # the markup of the pages it keeps (`PAGE_TEMPLATES`, the worker itself among them), flips this
  # digest: the browser installs the new worker, which fetches every page again, and the open app
  # reloads onto them once nobody is using it (agenda/app_update.js). Falls back to the time in dev
  # so iterating on the worker gives a fresh cache on every reload.
  #
  # The epoch is the manual knob, for a change neither of those sees (a helper's output, say).
  SW_CACHE_EPOCH = 3

  PAGE_TEMPLATES = [
    "app/views/agendas/**/*.erb",
    "app/views/agenda_items/**/*.erb",
    "app/views/agenda_people/**/*.erb",
    "app/views/agenda_accounts/**/*.erb",
    "app/views/layouts/application.html.erb",
    "app/views/layouts/_*.erb",
  ].freeze

  # Constant for the life of the process: only a deploy changes the files.
  def self.page_digest
    @page_digest ||= begin
      files = PAGE_TEMPLATES.flat_map { |glob| Rails.root.glob(glob).sort }
      # The name as well as the body, so adding or removing a partial counts.
      Digest::SHA1.hexdigest(files.flat_map { |path| [path.basename.to_s, path.read] }.join("\n"))
    end
  end

  def sw_cache_version
    parts = [
      SW_CACHE_EPOCH.to_s,
      Rails.application.config.assets.version.to_s,
      safe_asset_digest("application.js"),
      safe_asset_digest("application.css"),
      AgendasHelper.page_digest,
    ]
    digest = Digest::SHA1.hexdigest(parts.compact.join("|"))[0, 12]
    Rails.env.development? ? "dev-#{Time.current.to_i}" : digest
  end

  private

  def safe_asset_digest(path)
    asset_path(path)
  rescue StandardError
    nil
  end
end
